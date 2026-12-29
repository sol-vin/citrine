require "socket"
require "../runtime/memory_map"

module Citrine
  module Debugger
    # Native client for PCSX2's PINE IPC binary protocol (TCP 127.0.0.1:28011 by default),
    # plus a built-in GDB Remote Serial Protocol (RSP) bridge (`PineGdbProxy`) so `radare2`
    # (`r2 -d gdb://127.0.0.1:<port>`) can inspect and patch live PCSX2 v2.x EE/SPRAM memory.
    class PineClient
      alias MM = Citrine::Runtime::MemoryMap

      OP_READ8        = 0x00_u8
      OP_READ16       = 0x01_u8
      OP_READ32       = 0x02_u8
      OP_READ64       = 0x03_u8
      OP_WRITE8       = 0x04_u8
      OP_WRITE16      = 0x05_u8
      OP_WRITE32      = 0x06_u8
      OP_WRITE64      = 0x07_u8
      OP_VERSION      = 0x08_u8
      OP_SAVE_STATE   = 0x09_u8
      OP_LOAD_STATE   = 0x0A_u8
      OP_TITLE        = 0x0B_u8
      OP_ID           = 0x0C_u8
      OP_UUID         = 0x0D_u8
      OP_GAME_VERSION = 0x0E_u8
      OP_STATUS       = 0x0F_u8

      IPC_OK   = 0x00_u8
      IPC_FAIL = 0xFF_u8

      enum EmuStatus : UInt32
        Running  = 0
        Paused   = 1
        Shutdown = 2
      end

      struct TelemetrySnapshot
        getter primary_canary : UInt32
        getter mid_canary : UInt32
        getter end_canary : UInt32
        getter stack_canary : UInt32
        getter frame_counter : UInt32
        getter pad_buttons : UInt32
        getter gc_disabled : Bool
        getter gc_threshold : UInt32
        getter gc_alloc_since : UInt32
        getter gc_total_bytes : UInt32
        getter active_reg_end : UInt32
        getter current_fiber : Int32
        getter fiber_count : UInt32
        getter heap_top : UInt32
        getter scratch_ptr : UInt32
        getter overflow_ptr : UInt32
        getter context_depth : UInt32
        getter free_bytes : UInt32
        getter gc_cycles : UInt32
        getter post_init_mark : UInt32
        getter scratch_canary : UInt32
        getter explicit_allocs : UInt32

        def initialize(
          @primary_canary : UInt32,
          @mid_canary : UInt32,
          @end_canary : UInt32,
          @stack_canary : UInt32,
          @frame_counter : UInt32,
          @pad_buttons : UInt32,
          @gc_disabled : Bool,
          @gc_threshold : UInt32,
          @gc_alloc_since : UInt32,
          @gc_total_bytes : UInt32,
          @active_reg_end : UInt32,
          @current_fiber : Int32,
          @fiber_count : UInt32,
          @heap_top : UInt32,
          @scratch_ptr : UInt32,
          @overflow_ptr : UInt32,
          @context_depth : UInt32,
          @free_bytes : UInt32,
          @gc_cycles : UInt32,
          @post_init_mark : UInt32,
          @scratch_canary : UInt32 = MM::SCRATCH_CANARY_MAGIC,
          @explicit_allocs : UInt32 = 0_u32,
        )
        end

        def primary_canary_valid? : Bool
          @primary_canary == MM::PRIMARY_CANARY_MAGIC
        end

        def mid_canary_valid? : Bool
          @mid_canary == MM::MID_CANARY_MAGIC
        end

        def end_canary_valid? : Bool
          @end_canary == MM::END_CANARY_MAGIC
        end

        def stack_canary_valid? : Bool
          @stack_canary == MM::STACK_CANARY_MAGIC
        end

        def scratch_canary_valid? : Bool
          @scratch_canary == MM::SCRATCH_CANARY_MAGIC
        end

        def canaries_valid? : Bool
          primary_canary_valid? && mid_canary_valid? && end_canary_valid? && stack_canary_valid? && scratch_canary_valid?
        end

        def memory_bounds_valid? : Bool
          reg_base = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_BASE.to_u32
          reg_lim = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_LIMIT.to_u32
          heap_ok = (@heap_top == 0_u32) || (@heap_top >= MM::HEAP_BASE && @heap_top <= MM::HEAP_LIMIT)
          scr_ok = (@scratch_ptr == 0_u32) || (@scratch_ptr >= MM::SCRATCH_BASE && @scratch_ptr <= MM::SCRATCH_SAFE_LIMIT)
          ovf_ok = (@overflow_ptr == 0_u32) || (@overflow_ptr >= MM::REG_OVERFLOW_BASE && @overflow_ptr <= MM::REG_OVERFLOW_LIMIT)
          reg_ok = (@active_reg_end == 0_u32) || (@active_reg_end >= reg_base && @active_reg_end <= reg_lim)
          heap_ok && scr_ok && ovf_ok && reg_ok
        end

        def mapped_heap_bytes : UInt32
          @heap_top >= MM::HEAP_BASE ? (@heap_top - MM::HEAP_BASE) : 0_u32
        end

        def live_heap_bytes : UInt32
          mapped = mapped_heap_bytes
          mapped > @free_bytes ? (mapped - @free_bytes) : 0_u32
        end

        def active_spram_regs : Int32
          base = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_BASE.to_u32
          return 0 if @active_reg_end <= base
          ((@active_reg_end - base) // 4).to_i32
        end
      end

      struct DumpBundle
        getter label : String
        getter rdram_path : String
        getter spram_path : String
        getter telemetry_before : TelemetrySnapshot
        getter telemetry_after : TelemetrySnapshot
        getter elapsed_seconds : Float64

        def initialize(
          @label : String,
          @rdram_path : String,
          @spram_path : String,
          @telemetry_before : TelemetrySnapshot,
          @telemetry_after : TelemetrySnapshot,
          @elapsed_seconds : Float64,
        )
        end
      end

      getter host : String
      getter slot : Int32
      property connect_timeout : Time::Span
      property io_timeout : Time::Span

      def initialize(
        @slot : Int32 = 28011,
        @host : String = "127.0.0.1",
        @connect_timeout : Time::Span = 0.6.seconds,
        @io_timeout : Time::Span = 1.5.seconds,
      )
      end

      private def transact_on(sock : TCPSocket, payload : Bytes) : Bytes?
        total_req = (4 + payload.size).to_u32
        req = Bytes.new(total_req.to_i)
        IO::ByteFormat::LittleEndian.encode(total_req, req[0, 4])
        req[4, payload.size].copy_from(payload)
        sock.write(req)
        sock.flush

        hdr = Bytes.new(4)
        sock.read_fully(hdr)
        reply_len = IO::ByteFormat::LittleEndian.decode(UInt32, hdr)
        return nil if reply_len < 5_u32 || reply_len > 4_194_304_u32

        body_len = (reply_len - 4_u32).to_i
        body = Bytes.new(body_len)
        sock.read_fully(body)
        return nil unless body[0] == IPC_OK
        body[1, body_len - 1]
      rescue
        nil
      end

      private def transact(payload : Bytes) : Bytes?
        {% if flag?(:wasm32) %}
          nil
        {% else %}
          sock = TCPSocket.new(@host, @slot, connect_timeout: @connect_timeout)
          begin
            sock.read_timeout = @io_timeout
            sock.write_timeout = @io_timeout
            sock.tcp_nodelay = true
            transact_on(sock, payload)
          ensure
            sock.close rescue nil
          end
        {% end %}
      rescue
        nil
      end

      # High-throughput persistent-socket memory dump over PINE IPC.
      # Uses packed OP_READ64 (or OP_READ32 for SPRAM) batches up to `chunk_bytes` (default 64 KB)
      # over a single TCP connection so dumping all 32 MB of EE RDRAM completes in ~1-3 seconds.
      def read_region_fast(
        address : UInt32,
        length : Int32,
        chunk_bytes : Int32 = 65_536,
        use_read64 : Bool = true,
      ) : Bytes?
        return Bytes.empty if length <= 0
        {% if flag?(:wasm32) %}
          return nil
        {% else %}
          sock = TCPSocket.new(@host, @slot, connect_timeout: @connect_timeout)
          begin
            sock.read_timeout = 8.seconds
            sock.write_timeout = 8.seconds
            sock.tcp_nodelay = true

            out = Bytes.new(length)
            pos = 0

            while pos < length
              chunk_len = ::Math.min(length - pos, chunk_bytes)
              cur_addr = address &+ pos.to_u32
              step = (use_read64 && (cur_addr & 7_u32) == 0_u32 && (chunk_len & 7) == 0) ? 8 : 4
              op = step == 8 ? OP_READ64 : OP_READ32

              if (cur_addr & 3_u32) != 0_u32 || (chunk_len & 3) != 0
                # Fallback for unaligned tail
                sub = read_bytes(cur_addr, chunk_len)
                return nil unless sub
                out[pos, chunk_len].copy_from(sub)
                pos += chunk_len
                next
              end

              cmd_count = chunk_len // step
              req = Bytes.new(cmd_count * 5)
              k = 0
              while k < cmd_count
                off = k * 5
                req[off] = op
                IO::ByteFormat::LittleEndian.encode(cur_addr &+ (k * step).to_u32, req[off + 1, 4])
                k += 1
              end

              rep = transact_on(sock, req)
              if rep.nil? && use_read64
                # Retry this chunk with OP_READ32 if emulator rejects OP_READ64 on region
                use_read64 = false
                next
              end
              return nil unless rep && rep.size >= chunk_len
              out[pos, chunk_len].copy_from(rep[0, chunk_len])
              pos += chunk_len
            end

            out
          ensure
            sock.close rescue nil
          end
        {% end %}
      rescue
        nil
      end

      # Captures a complete 32 MB EE RDRAM + 16 KB SPRAM snapshot pair to `out_dir`.
      def dump_ps2_memory(out_dir : String, label : String = "snap") : DumpBundle?
        Dir.mkdir_p(out_dir)
        t0 = Time.instant
        snap_before = read_telemetry
        return nil unless snap_before

        rdram = read_region_fast(0x00000000_u32, MM::RDRAM_LIMIT.to_i32, chunk_bytes: 65_536, use_read64: true)
        return nil unless rdram && rdram.size == MM::RDRAM_LIMIT.to_i32

        spram = read_region_fast(MM::SPRAM_BASE, MM::SPRAM_SIZE.to_i32, chunk_bytes: 16_384, use_read64: false)
        return nil unless spram && spram.size == MM::SPRAM_SIZE.to_i32

        # Re-synchronize the active mapped Managed GC Heap slice [HEAP_BASE .. heap_top) and SPRAM
        # back-to-back (< 1 ms) so live unpaused dumps never tear free-list pointers across the ~0.8s 32 MB read.
        4.times do
          ht_before = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_HEAP_TOP, 4])
          fl_before = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_FREE_LIST_HEAD, 4])
          fb_before = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_FREE_BYTES, 4])
          break if ht_before <= MM::HEAP_BASE || ht_before > MM::HEAP_LIMIT
          mapped_len = ((ht_before - MM::HEAP_BASE).to_i32 + 65_536).clamp(0, (MM::HEAP_LIMIT - MM::HEAP_BASE).to_i32)
          mapped_len = (mapped_len + 7) & ~7
          heap_sub = read_region_fast(MM::HEAP_BASE, mapped_len, chunk_bytes: 65_536, use_read64: true)
          spram_after = read_region_fast(MM::SPRAM_BASE, MM::SPRAM_SIZE.to_i32, chunk_bytes: 16_384, use_read64: false)
          break unless heap_sub && heap_sub.size == mapped_len && spram_after && spram_after.size == MM::SPRAM_SIZE.to_i32
          rdram[MM::HEAP_BASE.to_i32, mapped_len].copy_from(heap_sub)
          spram = spram_after
          ht_after = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_HEAP_TOP, 4])
          fl_after = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_FREE_LIST_HEAD, 4])
          fb_after = IO::ByteFormat::LittleEndian.decode(UInt32, spram[MM::SPRAM_FREE_BYTES, 4])
          break if ht_after == ht_before && fl_after == fl_before && fb_after == fb_before
        end

        snap_after = read_telemetry || snap_before
        elapsed = (Time.instant - t0).total_seconds

        rdram_path = File.join(out_dir, "rdram_#{label}.bin")
        spram_path = File.join(out_dir, "spram_#{label}.bin")
        File.write(rdram_path, rdram)
        File.write(spram_path, spram)

        DumpBundle.new(
          label: label,
          rdram_path: rdram_path,
          spram_path: spram_path,
          telemetry_before: snap_before,
          telemetry_after: snap_after,
          elapsed_seconds: elapsed
        )
      end

      def available? : Bool
        !status.nil?
      end

      def status : EmuStatus?
        if rep = transact(Bytes[OP_STATUS])
          return nil if rep.size < 4
          raw = IO::ByteFormat::LittleEndian.decode(UInt32, rep[0, 4])
          EmuStatus.from_value?(raw)
        end
        nil
      end

      def version : String?
        read_ipc_string(OP_VERSION)
      end

      def title : String?
        read_ipc_string(OP_TITLE)
      end

      private def read_ipc_string(op : UInt8) : String?
        if rep = transact(Bytes[op])
          return nil if rep.size < 4
          slen = IO::ByteFormat::LittleEndian.decode(UInt32, rep[0, 4]).to_i
          return "" if slen <= 0
          avail = ::Math.min(slen, rep.size - 4)
          str_slice = rep[4, avail]
          nul = str_slice.index(0_u8)
          return nul ? String.new(str_slice[0, nul]) : String.new(str_slice)
        end
        nil
      end

      def read8(address : UInt32) : UInt8?
        buf = Bytes.new(5)
        buf[0] = OP_READ8
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        if rep = transact(buf)
          return rep[0] if rep.size >= 1
        end
        nil
      end

      def read16(address : UInt32) : UInt16?
        buf = Bytes.new(5)
        buf[0] = OP_READ16
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        if rep = transact(buf)
          return IO::ByteFormat::LittleEndian.decode(UInt16, rep[0, 2]) if rep.size >= 2
        end
        nil
      end

      def read32(address : UInt32) : UInt32?
        buf = Bytes.new(5)
        buf[0] = OP_READ32
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        if rep = transact(buf)
          return IO::ByteFormat::LittleEndian.decode(UInt32, rep[0, 4]) if rep.size >= 4
        end
        nil
      end

      def read64(address : UInt32) : UInt64?
        buf = Bytes.new(5)
        buf[0] = OP_READ64
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        if rep = transact(buf)
          return IO::ByteFormat::LittleEndian.decode(UInt64, rep[0, 8]) if rep.size >= 8
        end
        nil
      end

      # Batched high-throughput memory read using packed PINE commands (up to 1 KB per IPC frame).
      def read_bytes(address : UInt32, length : Int32) : Bytes?
        return Bytes.empty if length <= 0
        out = Bytes.new(length)
        pos = 0

        while pos < length
          chunk_len = ::Math.min(length - pos, 1024)
          cur_addr = address &+ pos.to_u32
          req_io = IO::Memory.new
          expected_reply = 0
          c_off = 0

          while c_off < chunk_len
            addr_i = cur_addr &+ c_off.to_u32
            rem = chunk_len - c_off
            if (addr_i & 3_u32) == 0_u32 && rem >= 4
              req_io.write_byte(OP_READ32)
              req_io.write_bytes(addr_i, IO::ByteFormat::LittleEndian)
              c_off += 4
              expected_reply += 4
            else
              req_io.write_byte(OP_READ8)
              req_io.write_bytes(addr_i, IO::ByteFormat::LittleEndian)
              c_off += 1
              expected_reply += 1
            end
          end

          rep = transact(req_io.to_slice)
          return nil unless rep && rep.size >= expected_reply
          out[pos, chunk_len].copy_from(rep[0, chunk_len])
          pos += chunk_len
        end

        out
      end

      def write8(address : UInt32, val : UInt8) : Bool
        buf = Bytes.new(6)
        buf[0] = OP_WRITE8
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        buf[5] = val
        !transact(buf).nil?
      end

      def write16(address : UInt32, val : UInt16) : Bool
        buf = Bytes.new(7)
        buf[0] = OP_WRITE16
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        IO::ByteFormat::LittleEndian.encode(val, buf[5, 2])
        !transact(buf).nil?
      end

      def write32(address : UInt32, val : UInt32) : Bool
        buf = Bytes.new(9)
        buf[0] = OP_WRITE32
        IO::ByteFormat::LittleEndian.encode(address, buf[1, 4])
        IO::ByteFormat::LittleEndian.encode(val, buf[5, 4])
        !transact(buf).nil?
      end

      def write_bytes(address : UInt32, data : Bytes) : Bool
        return true if data.empty?
        pos = 0
        while pos < data.size
          chunk_len = ::Math.min(data.size - pos, 512)
          req_io = IO::Memory.new
          c_off = 0
          while c_off < chunk_len
            addr_i = address &+ (pos + c_off).to_u32
            rem = chunk_len - c_off
            if (addr_i & 3_u32) == 0_u32 && rem >= 4
              req_io.write_byte(OP_WRITE32)
              req_io.write_bytes(addr_i, IO::ByteFormat::LittleEndian)
              req_io.write(data[pos + c_off, 4])
              c_off += 4
            else
              req_io.write_byte(OP_WRITE8)
              req_io.write_bytes(addr_i, IO::ByteFormat::LittleEndian)
              req_io.write_byte(data[pos + c_off])
              c_off += 1
            end
          end
          return false if transact(req_io.to_slice).nil?
          pos += chunk_len
        end
        true
      end

      # Reads all Citrine VM, GC, SPRAM, and Stack Canary words in a single atomic PINE batch packet.
      def read_telemetry : TelemetrySnapshot?
        addrs = StaticArray[
          MM::SPRAM_BASE | MM::SPRAM_PRIMARY_CANARY.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_MID_CANARY.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_END_CANARY.to_u32,
          MM::MAIN_STACK_BOTTOM,
          MM::SPRAM_BASE | MM::SPRAM_FRAME_COUNTER.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_PAD_BUTTONS.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_GC_DISABLED.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_GC_THRESHOLD.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_GC_ALLOC_SINCE.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_GC_TOTAL_BYTES.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_ACTIVE_REG_END.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_CURRENT_FIBER.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_FIBER_COUNT.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_HEAP_TOP.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_SCRATCH_PTR.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_OVERFLOW_PTR.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_CONTEXT_DEPTH.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_FREE_BYTES.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_GC_CYCLES.to_u32,
          MM::SPRAM_BASE | MM::SPRAM_POST_INIT_MARK.to_u32,
          MM::SCRATCH_CANARY_ADDR,
          MM::SPRAM_BASE | MM::SPRAM_EXPLICIT_ALLOCS.to_u32,
        ]

        req = Bytes.new(addrs.size * 5)
        addrs.each_with_index do |a, i|
          off = i * 5
          req[off] = OP_READ32
          IO::ByteFormat::LittleEndian.encode(a, req[off + 1, 4])
        end

        rep = transact(req)
        return nil unless rep && rep.size >= addrs.size * 4

        w = ->(idx : Int32) : UInt32 {
          IO::ByteFormat::LittleEndian.decode(UInt32, rep[idx * 4, 4])
        }

        TelemetrySnapshot.new(
          primary_canary: w.call(0),
          mid_canary: w.call(1),
          end_canary: w.call(2),
          stack_canary: w.call(3),
          frame_counter: w.call(4),
          pad_buttons: w.call(5),
          gc_disabled: w.call(6) != 0_u32,
          gc_threshold: w.call(7),
          gc_alloc_since: w.call(8),
          gc_total_bytes: w.call(9),
          active_reg_end: w.call(10),
          current_fiber: w.call(11).to_i32!,
          fiber_count: w.call(12),
          heap_top: w.call(13),
          scratch_ptr: w.call(14),
          overflow_ptr: w.call(15),
          context_depth: w.call(16),
          free_bytes: w.call(17),
          gc_cycles: w.call(18),
          post_init_mark: w.call(19),
          scratch_canary: w.call(20),
          explicit_allocs: w.call(21),
        )
      end

      # Injects an atomic single-frame virtual Port 0 button tap via SPRAM_VIRTUAL_PAD (0x7000004C hi16).
      # Consumed automatically by `Citrine_EndDrawing` so edge-triggered toggles fire for 1 exact frame.
      def tap_button(mask : UInt16) : Bool
        cur = read32(MM::SPRAM_BASE | MM::SPRAM_VIRTUAL_PAD.to_u32) || 0_u32
        held = cur & 0xFFFF_u32
        write32(MM::SPRAM_BASE | MM::SPRAM_VIRTUAL_PAD.to_u32, held | (mask.to_u32 << 16))
      end

      # Holds virtual Port 0 buttons continuously until `release_buttons` or `hold_buttons(0)` is called.
      def hold_buttons(mask : UInt16) : Bool
        cur = read32(MM::SPRAM_BASE | MM::SPRAM_VIRTUAL_PAD.to_u32) || 0_u32
        tap = cur & 0xFFFF_0000_u32
        write32(MM::SPRAM_BASE | MM::SPRAM_VIRTUAL_PAD.to_u32, tap | mask.to_u32)
      end

      def release_buttons : Bool
        write32(MM::SPRAM_BASE | MM::SPRAM_VIRTUAL_PAD.to_u32, 0_u32)
      end
    end

    # Local GDB Remote Serial Protocol (RSP) proxy translating `radare2 -d gdb://127.0.0.1:<gdb_port>`
    # memory/register queries into PCSX2 PINE IPC calls.
    class PineGdbProxy
      getter gdb_port : Int32
      getter pine : PineClient
      getter running : Bool = false
      @server : TCPServer? = nil

      def initialize(@gdb_port : Int32 = 1234, pine_slot : Int32 = 28011, host : String = "127.0.0.1")
        @pine = PineClient.new(slot: pine_slot, host: host)
      end

      def start : Bool
        return true if @running
        {% if flag?(:wasm32) %}
          false
        {% else %}
          srv = TCPServer.new("127.0.0.1", @gdb_port)
          @server = srv
          @running = true
          spawn do
            while @running
              begin
                if accepted = srv.accept?
                  sock = accepted
                  spawn { handle_client(sock) }
                else
                  break
                end
              rescue
                break unless @running
              end
            end
          end
          true
        {% end %}
      rescue
        false
      end

      def stop
        @running = false
        @server.try { |s| s.close rescue nil }
        @server = nil
      end

      private def handle_client(client : TCPSocket)
        client.sync = true
        client.tcp_nodelay = true
        no_ack = false

        while @running
          b = client.read_byte
          break unless b
          ch = b.chr
          if b == 0x03_u8
            send_rsp(client, "S05", no_ack)
            next
          elsif ch == '+' || ch == '-'
            next
          elsif ch != '$'
            next
          end

          cmd_io = IO::Memory.new
          while (cb = client.read_byte)
            break if cb == '#'.ord.to_u8
            cmd_io.write_byte(cb)
          end
          # Consume 2 checksum hex bytes
          client.read_byte
          client.read_byte

          unless no_ack
            client.write_byte('+'.ord.to_u8)
            client.flush
          end

          cmd = cmd_io.to_s
          if cmd == "QStartNoAckMode"
            send_rsp(client, "OK", no_ack)
            no_ack = true
            next
          end

          resp = dispatch_rsp(cmd)
          break if resp.nil?
          send_rsp(client, resp, no_ack)
          break if cmd == "k" || cmd.starts_with?("D")
        end
      rescue
      ensure
        client.close rescue nil
      end

      private def send_rsp(client : TCPSocket, payload : String, no_ack : Bool)
        csum = payload.bytes.reduce(0_u8) { |acc, byte| acc &+ byte }.to_s(16).rjust(2, '0')
        client << "$" << payload << "#" << csum
        client.flush
      end

      private def encode_le32_hex(val : UInt32) : String
        b0 = (val & 0xFF).to_s(16).rjust(2, '0')
        b1 = ((val >> 8) & 0xFF).to_s(16).rjust(2, '0')
        b2 = ((val >> 16) & 0xFF).to_s(16).rjust(2, '0')
        b3 = ((val >> 24) & 0xFF).to_s(16).rjust(2, '0')
        "#{b0}#{b1}#{b2}#{b3}"
      end

      private def dispatch_rsp(cmd : String) : String?
        case
        when cmd.starts_with?("qSupported")
          "PacketSize=1000;QStartNoAckMode+"
        when cmd == "?"
          "S05"
        when cmd.starts_with?("H")
          "OK"
        when cmd == "qAttached"
          "1"
        when cmd == "qC"
          "QC1"
        when cmd == "qfThreadInfo"
          "m1"
        when cmd == "qsThreadInfo"
          "l"
        when cmd == "g"
          # 38 MIPS 32-bit registers (GPR0..31, SR, LO, HI, BADVADDR, CAUSE, PC)
          String.build do |io|
            38.times do |idx|
              word = case idx
                     when 29 then Citrine::Runtime::MemoryMap::MAIN_STACK_TOP
                     when 30 then Citrine::Runtime::MemoryMap::SPRAM_BASE | Citrine::Runtime::MemoryMap::SPRAM_REG_WINDOW_BASE.to_u32
                     when 37 then Citrine::Runtime::MemoryMap::TEXT_BASE
                     else         0_u32
                     end
              io << encode_le32_hex(word)
            end
          end
        when cmd.starts_with?("p")
          reg_idx = cmd[1..-1].to_i?(16) || 0
          word = case reg_idx
                 when 29 then Citrine::Runtime::MemoryMap::MAIN_STACK_TOP
                 when 30 then Citrine::Runtime::MemoryMap::SPRAM_BASE | Citrine::Runtime::MemoryMap::SPRAM_REG_WINDOW_BASE.to_u32
                 when 37 then Citrine::Runtime::MemoryMap::TEXT_BASE
                 else         0_u32
                 end
          encode_le32_hex(word)
        when cmd.starts_with?("m")
          parts = cmd[1..-1].split(",")
          return "E01" unless parts.size == 2
          addr64 = parts[0].to_u64?(16)
          len = parts[1].to_i?(16)
          return "E01" unless addr64 && len && len >= 0
          addr32 = (addr64 & 0xFFFF_FFFF_u64).to_u32
          if bytes = @pine.read_bytes(addr32, len)
            bytes.hexstring
          else
            "E01"
          end
        when cmd.starts_with?("M")
          hdr_and_data = cmd[1..-1].split(":", 2)
          return "E01" unless hdr_and_data.size == 2
          addr_len = hdr_and_data[0].split(",")
          return "E01" unless addr_len.size == 2
          addr64 = addr_len[0].to_u64?(16)
          len = addr_len[1].to_i?(16)
          hex = hdr_and_data[1]
          return "E01" unless addr64 && len && hex.size >= len * 2
          raw = Bytes.new(len) { |i| hex[i * 2, 2].to_u8(16) }
          @pine.write_bytes((addr64 & 0xFFFF_FFFF_u64).to_u32, raw) ? "OK" : "E01"
        when cmd == "c", cmd == "s", cmd.starts_with?("vCont")
          "S05"
        when cmd == "k", cmd.starts_with?("D")
          "OK"
        else
          ""
        end
      end
    end
  end
end
