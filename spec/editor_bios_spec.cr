require "./spec_helper"
require "http/server"
require "../src/citrine/cli/editor_command"
require "../src/citrine/debugger/pcsx2_bridge"

describe "Citrine Web Studio Local BIOS Discovery & Security" do
  it "validates genuine 4 MB PS2 BIOS ROMDIR headers and rejects non-BIOS files" do
    tmp_dir = File.join(Dir.tempdir, "citrine_bios_spec_#{Process.pid}_#{Random.rand(100_000)}")
    Dir.mkdir_p(tmp_dir)
    begin
      short_path = File.join(tmp_dir, "too_small.bin")
      File.write(short_path, Bytes.new(1024, 0_u8))
      Citrine::Debugger::Pcsx2Bridge.valid_ps2_bios_file?(short_path).should be_false

      garbage_path = File.join(tmp_dir, "garbage_4mb.bin")
      File.write(garbage_path, Bytes.new(4_194_304, 0xAA_u8))
      Citrine::Debugger::Pcsx2Bridge.valid_ps2_bios_file?(garbage_path).should be_false

      valid_path = File.join(tmp_dir, "scph39001.bin")
      bios_bytes = Bytes.new(4_194_304, 0_u8)
      # Place RESET\0 + ROMDIR\0 header at 16-byte aligned offset 0x100
      "RESET".to_slice.copy_to(bios_bytes[0x100, 5])
      "ROMDIR".to_slice.copy_to(bios_bytes[0x110, 6])
      File.write(valid_path, bios_bytes)
      Citrine::Debugger::Pcsx2Bridge.valid_ps2_bios_file?(valid_path).should be_true
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end

  it "restricts loopback_host? strictly to localhost / 127.0.0.1 / ::1" do
    Citrine::CLI::EditorCommand.loopback_host?("127.0.0.1").should be_true
    Citrine::CLI::EditorCommand.loopback_host?("localhost").should be_true
    Citrine::CLI::EditorCommand.loopback_host?("::1").should be_true
    Citrine::CLI::EditorCommand.loopback_host?("[::1]").should be_true

    Citrine::CLI::EditorCommand.loopback_host?("0.0.0.0").should be_false
    Citrine::CLI::EditorCommand.loopback_host?("::").should be_false
    Citrine::CLI::EditorCommand.loopback_host?("192.168.1.3").should be_false
  end

  it "serves /api/local-bios on loopback, blocks non-loopback, and supports HTTP Range requests" do
    tmp_dir = File.join(Dir.tempdir, "citrine_editor_http_spec_#{Process.pid}_#{Random.rand(100_000)}")
    Dir.mkdir_p(tmp_dir)
    begin
      File.write(File.join(tmp_dir, "index.html"), "<html>ok</html>")
      bios_path = File.join(tmp_dir, "scph39001.bin")
      bios_bytes = Bytes.new(4_194_304) { |idx| (idx & 0xFF).to_u8 }
      "RESET".to_slice.copy_to(bios_bytes[0x100, 5])
      "ROMDIR".to_slice.copy_to(bios_bytes[0x110, 6])
      File.write(bios_path, bios_bytes)

      root_norm = File.expand_path(tmp_dir).tr("\\", "/").rstrip('/')
      {% if flag?(:win32) %}
        root_norm = root_norm.downcase
      {% end %}
      root_norm += "/"

      # 1. Loopback info -> 200 available
      req1 = HTTP::Request.new("GET", "/api/local-bios/info")
      io1 = IO::Memory.new
      res1 = HTTP::Server::Response.new(io1)
      ctx1 = HTTP::Server::Context.new(req1, res1)
      Citrine::CLI::EditorCommand.handle_request(ctx1, tmp_dir, root_norm, nil, bios_path, true)
      res1.close
      res1.status_code.should eq(200)
      io1.to_s.includes?("\"available\":true").should be_true
      io1.to_s.includes?("scph39001.bin").should be_true

      # 2. Non-loopback info -> 403 Forbidden
      req2 = HTTP::Request.new("GET", "/api/local-bios/info")
      io2 = IO::Memory.new
      res2 = HTTP::Server::Response.new(io2)
      ctx2 = HTTP::Server::Context.new(req2, res2)
      Citrine::CLI::EditorCommand.handle_request(ctx2, tmp_dir, root_norm, nil, bios_path, false)
      res2.close
      res2.status_code.should eq(403)

      # 3. HTTP Byte-Range request on /api/local-bios/data -> 206 Partial Content
      hdrs = HTTP::Headers{"Range" => "bytes=256-277"}
      req3 = HTTP::Request.new("GET", "/api/local-bios/data", hdrs)
      io3 = IO::Memory.new
      res3 = HTTP::Server::Response.new(io3)
      ctx3 = HTTP::Server::Context.new(req3, res3)
      Citrine::CLI::EditorCommand.handle_request(ctx3, tmp_dir, root_norm, nil, bios_path, true)
      res3.close
      res3.status_code.should eq(206)
      res3.headers["Content-Range"].should eq("bytes 256-277/4194304")
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end
end
