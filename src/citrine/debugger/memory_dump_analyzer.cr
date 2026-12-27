require "json"
require "../runtime/memory_map"

module Citrine
  module Debugger
    # Full forensic analyzer for 32 MB PlayStation 2 EE RDRAM (`0x00000000..0x01FFFFFF`)
    # and 16 KB Scratchpad RAM (`0x70000000..0x70003FFF`) binary memory dumps.
    #
    # Validates all 5 hardware canaries, compares `.text` / `.rodata` against the compiled ELF,
    # walks every 16-byte GC chunk header and coalesced free-list node across the 18 MB managed heap,
    # verifies zero stray writes into unmapped RDRAM tails/gaps, measures main stack & scratch high-water
    # marks, and diffs multiple snapshots (`t0 -> t1 -> t2`) to catch any monotonic leak or corruption.
    class MemoryDumpAnalyzer
      alias MM = Citrine::Runtime::MemoryMap
      alias OL = Citrine::Runtime::ObjectLayout

      struct RegionSummary
        include JSON::Serializable

        getter name : String
        getter start_addr : UInt32
        getter end_addr : UInt32
        getter size_bytes : UInt32
        getter non_zero_bytes : UInt32
        getter first_non_zero_addr : UInt32?
        getter last_non_zero_addr : UInt32?
        getter status : String
        getter notes : String

        def initialize(
          @name : String,
          @start_addr : UInt32,
          @end_addr : UInt32,
          @size_bytes : UInt32,
          @non_zero_bytes : UInt32,
          @first_non_zero_addr : UInt32?,
          @last_non_zero_addr : UInt32?,
          @status : String,
          @notes : String = "",
        )
        end
      end

      struct HeapTagStats
        include JSON::Serializable

        getter tag_hex : String
        getter raw_flags_tag : UInt32
        getter is_atomic : Bool
        getter is_explicit : Bool
        getter is_struct : Bool
        getter chunk_count : Int32
        getter payload_bytes : UInt64

        def initialize(
          @tag_hex : String,
          @raw_flags_tag : UInt32,
          @is_atomic : Bool,
          @is_explicit : Bool,
          @is_struct : Bool,
          @chunk_count : Int32,
          @payload_bytes : UInt64,
        )
        end
      end

      struct HeapWalkReport
        include JSON::Serializable

        getter heap_base : UInt32
        getter heap_top : UInt32
        getter mapped_bytes : UInt32
        getter alive_chunks : Int32
        getter marked_chunks : Int32
        getter freed_chunks : Int32
        getter corrupt_chunks : Int32
        getter alive_payload_bytes : UInt64
        getter freed_payload_bytes : UInt64
        getter header_overhead_bytes : UInt64
        getter free_list_head : UInt32
        getter free_list_nodes : Int32
        getter free_list_walk_bytes : UInt64
        getter free_list_spram_bytes : UInt32
        getter free_list_valid : Bool
        getter unpoisoned_freed_words : Int32
        getter rewound_poisoned_chunks : Int32
        getter rewound_poisoned_bytes : UInt32
        getter unmapped_tail_non_zero_bytes : UInt32
        getter unmapped_tail_first_addr : UInt32?
        getter tag_histogram : Array(HeapTagStats)
        getter errors : Array(String)

        def initialize(
          @heap_base : UInt32,
          @heap_top : UInt32,
          @mapped_bytes : UInt32,
          @alive_chunks : Int32,
          @marked_chunks : Int32,
          @freed_chunks : Int32,
          @corrupt_chunks : Int32,
          @alive_payload_bytes : UInt64,
          @freed_payload_bytes : UInt64,
          @header_overhead_bytes : UInt64,
          @free_list_head : UInt32,
          @free_list_nodes : Int32,
          @free_list_walk_bytes : UInt64,
          @free_list_spram_bytes : UInt32,
          @free_list_valid : Bool,
          @unpoisoned_freed_words : Int32,
          @rewound_poisoned_chunks : Int32,
          @rewound_poisoned_bytes : UInt32,
          @unmapped_tail_non_zero_bytes : UInt32,
          @unmapped_tail_first_addr : UInt32?,
          @tag_histogram : Array(HeapTagStats),
          @errors : Array(String),
        )
        end
      end

      struct AuditReport
        include JSON::Serializable

        getter label : String
        getter rdram_size : Int32
        getter spram_size : Int32
        getter frame_counter : UInt32
        getter primary_canary : UInt32
        getter mid_canary : UInt32
        getter end_canary : UInt32
        getter scratch_canary : UInt32
        getter stack_canary : UInt32
        getter canaries_valid : Bool
        getter heap_top : UInt32
        getter scratch_ptr : UInt32
        getter post_init_mark : UInt32
        getter overflow_ptr : UInt32
        getter active_reg_end : UInt32
        getter gc_cycles : UInt32
        getter gc_total_bytes : UInt32
        getter free_bytes : UInt32
        getter explicit_allocs : UInt32
        getter fiber_count : UInt32
        getter context_depth : UInt32
        getter panic_buf_clean : Bool
        getter panic_buf_text : String
        getter text_matches_elf : Bool?
        getter text_mismatch_bytes : Int32
        getter rodata_matches_elf : Bool?
        getter rodata_mismatch_bytes : Int32
        getter main_stack_used_bytes : UInt32
        getter main_stack_lowest_addr : UInt32
        getter unused_fiber_slots_non_zero : UInt32
        getter regions : Array(RegionSummary)
        getter heap_walk : HeapWalkReport
        getter errors : Array(String)
        getter warnings : Array(String)

        def initialize(
          @label : String,
          @rdram_size : Int32,
          @spram_size : Int32,
          @frame_counter : UInt32,
          @primary_canary : UInt32,
          @mid_canary : UInt32,
          @end_canary : UInt32,
          @scratch_canary : UInt32,
          @stack_canary : UInt32,
          @canaries_valid : Bool,
          @heap_top : UInt32,
          @scratch_ptr : UInt32,
          @post_init_mark : UInt32,
          @overflow_ptr : UInt32,
          @active_reg_end : UInt32,
          @gc_cycles : UInt32,
          @gc_total_bytes : UInt32,
          @free_bytes : UInt32,
          @explicit_allocs : UInt32,
          @fiber_count : UInt32,
          @context_depth : UInt32,
          @panic_buf_clean : Bool,
          @panic_buf_text : String,
          @text_matches_elf : Bool?,
          @text_mismatch_bytes : Int32,
          @rodata_matches_elf : Bool?,
          @rodata_mismatch_bytes : Int32,
          @main_stack_used_bytes : UInt32,
          @main_stack_lowest_addr : UInt32,
          @unused_fiber_slots_non_zero : UInt32,
          @regions : Array(RegionSummary),
          @heap_walk : HeapWalkReport,
          @errors : Array(String),
          @warnings : Array(String),
        )
        end

        def valid? : Bool
          @errors.empty?
        end

        def to_markdown : String
          String.build do |io|
            io.puts "# PS2 32 MB Memory Dump Audit — `#{@label}`"
            io.puts ""
            io.puts "- **Verdict**: #{valid? ? "PASS (0 errors)" : "FAIL (#{@errors.size} error(s))"}"
            io.puts "- **Frame Counter**: `#{@frame_counter}`"
            io.puts sprintf("- **Hardware Canaries (5/5)**: %s (`primary=0x%08X`, `mid=0x%08X`, `end=0x%08X`, `scratch=0x%08X`, `stack=0x%08X`)",
              @canaries_valid ? "ALL VALID" : "CORRUPTED",
              @primary_canary, @mid_canary, @end_canary, @scratch_canary, @stack_canary)
            io.puts sprintf("- **Managed Heap**: `heap_top=0x%08X` (%.2f KB mapped), alive=%d chunks (%.2f KB), freed=%d chunks (%.2f KB), corrupt=%d, tail_non_zero=%d B",
              @heap_top, @heap_walk.mapped_bytes / 1024.0,
              @heap_walk.alive_chunks, @heap_walk.alive_payload_bytes / 1024.0,
              @heap_walk.freed_chunks, @heap_walk.freed_payload_bytes / 1024.0,
              @heap_walk.corrupt_chunks, @heap_walk.unmapped_tail_non_zero_bytes)
            io.puts sprintf("- **GC & Explicit Allocs**: `total_alloc=%.2f KB`, `gc_cycles=%d`, `free_list_valid=%s` (`walk=%d B` vs `spram=%d B`), `explicit_allocs=%d`, `context_depth=%d`",
              @gc_total_bytes / 1024.0, @gc_cycles, @heap_walk.free_list_valid,
              @heap_walk.free_list_walk_bytes, @heap_walk.free_list_spram_bytes,
              @explicit_allocs, @context_depth)
            io.puts sprintf("- **Scratch / Overflow / Fibers / Stack**: `scratch_ptr=0x%08X` (`post_init=0x%08X`), `overflow_ptr=0x%08X`, `fibers=%d` (unused_nz=%d B), `main_stack_used=%d B` (lowest `0x%08X`)",
              @scratch_ptr, @post_init_mark, @overflow_ptr, @fiber_count, @unused_fiber_slots_non_zero,
              @main_stack_used_bytes, @main_stack_lowest_addr)
            unless @text_matches_elf.nil?
              io.puts "- **ELF Integrity**: `.text`=#{@text_matches_elf ? "EXACT MATCH" : "MISMATCH (#{@text_mismatch_bytes} B)"}, `.rodata`=#{@rodata_matches_elf ? "EXACT MATCH" : "MISMATCH (#{@rodata_mismatch_bytes} B)"}"
            end
            io.puts ""
            io.puts "## 32 MB RDRAM + 16 KB SPRAM Region Map"
            io.puts "| Region | Range | Size | Non-Zero | Active Span | Status | Notes |"
            io.puts "|---|---|---:|---:|---|---|---|"
            @regions.each do |r|
              span = if (f = r.first_non_zero_addr) && (l = r.last_non_zero_addr)
                       sprintf("`0x%08X..0x%08X`", f, l)
                     else
                       "— (all zero)"
                     end
              io.puts sprintf("| %s | `0x%08X..0x%08X` | %.1f KB | %d B | %s | %s | %s |",
                r.name, r.start_addr, r.end_addr, r.size_bytes / 1024.0, r.non_zero_bytes, span, r.status, r.notes)
            end
            io.puts ""
            io.puts "## Live Heap Chunk Histogram (by flags/tag)"
            io.puts "| Tag / Flags | Atomic | Explicit | Struct | Chunks | Payload Bytes |"
            io.puts "|---|---|---|---|---:|---:|"
            @heap_walk.tag_histogram.each do |h|
              io.puts sprintf("| `%s` | %s | %s | %s | %d | %d |",
                h.tag_hex, h.is_atomic ? "yes" : "no", h.is_explicit ? "yes" : "no",
                h.is_struct ? "yes" : "no", h.chunk_count, h.payload_bytes)
            end
            unless @errors.empty?
              io.puts ""
              io.puts "## Errors"
              @errors.each { |e| io.puts "- **ERROR**: #{e}" }
            end
            unless @warnings.empty?
              io.puts ""
              io.puts "## Warnings"
              @warnings.each { |w| io.puts "- **WARN**: #{w}" }
            end
          end
        end
      end

      struct TagDelta
        include JSON::Serializable

        getter tag_hex : String
        getter count_delta : Int64
        getter bytes_delta : Int64

        def initialize(@tag_hex : String, @count_delta : Int64, @bytes_delta : Int64)
        end
      end

      struct SnapshotDiffReport
        include JSON::Serializable

        getter early_label : String
        getter late_label : String
        getter frame_delta : Int64
        getter heap_top_delta : Int64
        getter alive_chunks_delta : Int64
        getter alive_payload_delta : Int64
        getter gc_total_bytes_delta : Int64
        getter gc_cycles_delta : Int64
        getter explicit_allocs_delta : Int64
        getter stack_used_delta : Int64
        getter unmapped_tail_delta : Int64
        getter bytes_per_frame : Float64
        getter tag_deltas : Array(TagDelta)
        getter anomalies : Array(String)

        def initialize(
          @early_label : String,
          @late_label : String,
          @frame_delta : Int64,
          @heap_top_delta : Int64,
          @alive_chunks_delta : Int64,
          @alive_payload_delta : Int64,
          @gc_total_bytes_delta : Int64,
          @gc_cycles_delta : Int64,
          @explicit_allocs_delta : Int64,
          @stack_used_delta : Int64,
          @unmapped_tail_delta : Int64,
          @bytes_per_frame : Float64,
          @tag_deltas : Array(TagDelta),
          @anomalies : Array(String),
        )
        end

        def leak_free? : Bool
          @anomalies.empty?
        end

        def to_markdown : String
          String.build do |io|
            io.puts "## Memory Diff: `#{@early_label}` -> `#{@late_label}`"
            io.puts "- **Frames Advanced**: `+#{@frame_delta}`"
            io.puts sprintf("- **Heap Top Delta**: `%+d B` | **Alive Chunks Delta**: `%+d` (`%+d B`)",
              @heap_top_delta, @alive_chunks_delta, @alive_payload_delta)
            io.puts sprintf("- **GC Total Alloc Delta**: `%+d B` (`%.2f B/frame`) | **GC Cycles**: `%+d` | **Explicit Allocs**: `%+d`",
              @gc_total_bytes_delta, @bytes_per_frame, @gc_cycles_delta, @explicit_allocs_delta)
            io.puts sprintf("- **Main Stack Delta**: `%+d B` | **Unmapped Tail Delta**: `%+d B`",
              @stack_used_delta, @unmapped_tail_delta)
            unless @tag_deltas.empty?
              io.puts "- **Changed Heap Tags**:"
              @tag_deltas.each do |td|
                io.puts sprintf("  - `%s`: %+d chunks (%+d B)", td.tag_hex, td.count_delta, td.bytes_delta)
              end
            end
            if @anomalies.empty?
              io.puts "- **Diff Verdict**: CLEAN (zero leaks, zero drift)"
            else
              io.puts "- **Diff Verdict**: ANOMALIES DETECTED"
              @anomalies.each { |a| io.puts "  - #{a}" }
            end
          end
        end
      end

      private def self.read_u32(buf : Bytes, offset : Int32) : UInt32
        return 0_u32 if offset < 0 || offset + 4 > buf.size
        IO::ByteFormat::LittleEndian.decode(UInt32, buf[offset, 4])
      end

      private def self.scan_range(buf : Bytes, base_vaddr : UInt32, start_off : Int32, length : Int32) : Tuple(UInt32, UInt32?, UInt32?)
        non_zero = 0_u32
        first_nz : UInt32? = nil
        last_nz : UInt32? = nil

        end_off = ::Math.min(start_off + length, buf.size)
        i = start_off
        # Fast 32-bit word stride scan for zero pages
        while i + 4 <= end_off
          w = IO::ByteFormat::LittleEndian.decode(UInt32, buf[i, 4])
          if w != 0_u32
            4.times do |b|
              if buf[i + b] != 0_u8
                non_zero += 1_u32
                addr = base_vaddr &+ (i + b - start_off).to_u32
                first_nz ||= addr
                last_nz = addr
              end
            end
          end
          i += 4
        end
        while i < end_off
          if buf[i] != 0_u8
            non_zero += 1_u32
            addr = base_vaddr &+ (i - start_off).to_u32
            first_nz ||= addr
            last_nz = addr
          end
          i += 1
        end
        {non_zero, first_nz, last_nz}
      end

      # Extracts PT_LOAD segments from an ELF32 little-endian binary as `{vaddr, bytes}` pairs.
      private def self.extract_elf_load_segments(elf_bytes : Bytes) : Array(Tuple(UInt32, Bytes))
        segs = [] of Tuple(UInt32, Bytes)
        return segs if elf_bytes.size < 52
        return segs unless elf_bytes[0] == 0x7F_u8 && elf_bytes[1] == 'E'.ord.to_u8 && elf_bytes[2] == 'L'.ord.to_u8 && elf_bytes[3] == 'F'.ord.to_u8

        e_phoff = read_u32(elf_bytes, 28).to_i32
        e_phentsize = IO::ByteFormat::LittleEndian.decode(UInt16, elf_bytes[42, 2]).to_i32
        e_phnum = IO::ByteFormat::LittleEndian.decode(UInt16, elf_bytes[44, 2]).to_i32

        e_phnum.times do |idx|
          off = e_phoff + idx * e_phentsize
          break if off + 32 > elf_bytes.size
          p_type = read_u32(elf_bytes, off)
          next unless p_type == 1_u32 # PT_LOAD
          p_offset = read_u32(elf_bytes, off + 4).to_i32
          p_vaddr = read_u32(elf_bytes, off + 8)
          p_filesz = read_u32(elf_bytes, off + 16).to_i32
          next if p_filesz <= 0 || p_offset + p_filesz > elf_bytes.size
          segs << {p_vaddr, elf_bytes[p_offset, p_filesz]}
        end
        segs
      end

      # Performs a full forensic audit of a 32 MB RDRAM + 16 KB SPRAM dump pair.
      def self.analyze(
        rdram : Bytes,
        spram : Bytes,
        label : String = "dump",
        elf_bytes : Bytes? = nil,
      ) : AuditReport
        errors = [] of String
        warnings = [] of String

        if rdram.size != MM::RDRAM_LIMIT.to_i32
          errors << "RDRAM dump size mismatch: expected #{MM::RDRAM_LIMIT} bytes, got #{rdram.size}"
        end
        if spram.size != MM::SPRAM_SIZE.to_i32
          errors << "SPRAM dump size mismatch: expected #{MM::SPRAM_SIZE} bytes, got #{spram.size}"
        end

        # 1. Read SPRAM control words & all 5 hardware canaries
        primary_canary = read_u32(spram, MM::SPRAM_PRIMARY_CANARY)
        mid_canary = read_u32(spram, MM::SPRAM_MID_CANARY)
        end_canary = read_u32(spram, MM::SPRAM_END_CANARY)
        scratch_canary = read_u32(rdram, MM::SCRATCH_CANARY_ADDR.to_i32)
        stack_canary = read_u32(rdram, MM::MAIN_STACK_BOTTOM.to_i32)

        frame_counter = read_u32(spram, MM::SPRAM_FRAME_COUNTER)
        heap_top = read_u32(spram, MM::SPRAM_HEAP_TOP)
        scratch_ptr = read_u32(spram, MM::SPRAM_SCRATCH_PTR)
        post_init_mark = read_u32(spram, MM::SPRAM_POST_INIT_MARK)
        overflow_ptr = read_u32(spram, MM::SPRAM_OVERFLOW_PTR)
        active_reg_end = read_u32(spram, MM::SPRAM_ACTIVE_REG_END)
        gc_cycles = read_u32(spram, MM::SPRAM_GC_CYCLES)
        gc_total_bytes = read_u32(spram, MM::SPRAM_GC_TOTAL_BYTES)
        free_list_head = read_u32(spram, MM::SPRAM_FREE_LIST_HEAD)
        free_bytes = read_u32(spram, MM::SPRAM_FREE_BYTES)
        explicit_allocs = read_u32(spram, MM::SPRAM_EXPLICIT_ALLOCS)
        fiber_count = read_u32(spram, MM::SPRAM_FIBER_COUNT)
        context_depth = read_u32(spram, MM::SPRAM_CONTEXT_DEPTH)

        canaries_valid = (primary_canary == MM::PRIMARY_CANARY_MAGIC) &&
                         (mid_canary == MM::MID_CANARY_MAGIC) &&
                         (end_canary == MM::END_CANARY_MAGIC) &&
                         (scratch_canary == MM::SCRATCH_CANARY_MAGIC) &&
                         (stack_canary == MM::STACK_CANARY_MAGIC)

        errors << sprintf("Primary SPRAM canary corrupted: 0x%08X", primary_canary) unless primary_canary == MM::PRIMARY_CANARY_MAGIC
        errors << sprintf("Mid SPRAM canary corrupted: 0x%08X", mid_canary) unless mid_canary == MM::MID_CANARY_MAGIC
        errors << sprintf("End SPRAM canary corrupted: 0x%08X", end_canary) unless end_canary == MM::END_CANARY_MAGIC
        errors << sprintf("Scratch/.pad canary corrupted: 0x%08X", scratch_canary) unless scratch_canary == MM::SCRATCH_CANARY_MAGIC
        errors << sprintf("Main Stack bottom canary corrupted: 0x%08X", stack_canary) unless stack_canary == MM::STACK_CANARY_MAGIC

        # 2. Pointer bounds checks
        reg_base = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_BASE.to_u32
        reg_lim = MM::SPRAM_BASE | MM::SPRAM_REG_WINDOW_LIMIT.to_u32
        if heap_top != 0_u32 && (heap_top < MM::HEAP_BASE || heap_top > MM::HEAP_LIMIT || (heap_top & 15_u32) != 0_u32)
          errors << sprintf("SPRAM_HEAP_TOP out of bounds or unaligned: 0x%08X", heap_top)
        end
        if scratch_ptr != 0_u32 && (scratch_ptr < MM::SCRATCH_BASE || scratch_ptr > MM::SCRATCH_SAFE_LIMIT)
          errors << sprintf("SPRAM_SCRATCH_PTR out of bounds: 0x%08X", scratch_ptr)
        end
        if overflow_ptr != 0_u32 && (overflow_ptr < MM::REG_OVERFLOW_BASE || overflow_ptr > MM::REG_OVERFLOW_LIMIT)
          errors << sprintf("SPRAM_OVERFLOW_PTR out of bounds: 0x%08X", overflow_ptr)
        end
        if active_reg_end != 0_u32 && (active_reg_end < reg_base || active_reg_end > reg_lim)
          errors << sprintf("SPRAM_ACTIVE_REG_END out of bounds: 0x%08X", active_reg_end)
        end

        # 3. Panic buffer check (0x002BFF00..0x002BFFFF)
        panic_slice = rdram.size >= (MM::PANIC_BUF_ADDR + 256).to_i32 ? rdram[MM::PANIC_BUF_ADDR.to_i32, 256] : Bytes.empty
        nul_idx = panic_slice.index(0_u8) || panic_slice.size
        panic_text = nul_idx > 0 ? String.new(panic_slice[0, nul_idx]) : ""
        panic_clean = panic_text.empty?
        unless panic_clean
          errors << "Emergency panic buffer at 0x002BFF00 is non-empty: '#{panic_text.strip}'"
        end

        # 4. Optional byte-exact ELF comparison for .text (0x00100000) and .rodata (0x00500000)
        text_matches : Bool? = nil
        text_mismatches = 0
        rodata_matches : Bool? = nil
        rodata_mismatches = 0
        elf_text_end = MM::TEXT_BASE
        elf_rodata_end = MM::RODATA_BASE

        if eb = elf_bytes
          extract_elf_load_segments(eb).each do |(vaddr, seg_bytes)|
            if vaddr == MM::TEXT_BASE && vaddr.to_i32 + seg_bytes.size <= rdram.size
              elf_text_end = vaddr + seg_bytes.size.to_u32
              mm = 0
              seg_bytes.each_with_index do |b, idx|
                mm += 1 if rdram[vaddr.to_i32 + idx] != b
              end
              text_mismatches = mm
              text_matches = (mm == 0)
              errors << ".text region modified in RDRAM (#{mm} mismatched bytes vs CITRINE.ELF)" if mm > 0
            elsif vaddr == MM::RODATA_BASE && vaddr.to_i32 + seg_bytes.size <= rdram.size
              elf_rodata_end = vaddr + seg_bytes.size.to_u32
              mm = 0
              seg_bytes.each_with_index do |b, idx|
                mm += 1 if rdram[vaddr.to_i32 + idx] != b
              end
              rodata_mismatches = mm
              rodata_matches = (mm == 0)
              errors << ".rodata region modified in RDRAM (#{mm} mismatched bytes vs CITRINE.ELF)" if mm > 0
            end
          end
        end

        # 5. Walk the 18 MB Managed GC Heap (0x00A00000..0x01BFFFFF)
        heap_walk = walk_managed_heap(rdram, heap_top, free_list_head, free_bytes)
        errors.concat(heap_walk.errors)

        # 6. Measure Main EE Stack high-water usage (0x01F00000..0x01FFFFFF)
        # Skip the 4-byte stack canary at 0x01F00000..0x01F00003 and find lowest non-zero byte above it.
        stack_nz, stack_first, _ = scan_range(rdram, MM::MAIN_STACK_BOTTOM + 4_u32, (MM::MAIN_STACK_BOTTOM + 4_u32).to_i32, (MM::RDRAM_LIMIT - MM::MAIN_STACK_BOTTOM - 4_u32).to_i32)
        main_stack_lowest = stack_first || MM::MAIN_STACK_TOP
        main_stack_used = MM::RDRAM_LIMIT > main_stack_lowest ? (MM::RDRAM_LIMIT - main_stack_lowest) : 0_u32
        if main_stack_used > 512_000_u32
          warnings << "Main EE stack high-water mark exceeded 500 KB (#{main_stack_used} B)"
        end

        # 7. Audit Fiber Slots (0x01D00000..0x01EFFFFF: 64 x 32 KB)
        clamped_fibers = ::Math.min(fiber_count.to_i32, MM::MAX_FIBERS)
        unused_fiber_start = MM::FIBER_SLOTS_BASE + (clamped_fibers.to_u32 * 32_768_u32)
        unused_fiber_len = MM::FIBER_SLOTS_LIMIT > unused_fiber_start ? (MM::FIBER_SLOTS_LIMIT - unused_fiber_start).to_i32 : 0
        unused_fiber_nz, unused_fiber_first, _ = scan_range(rdram, unused_fiber_start, unused_fiber_start.to_i32, unused_fiber_len)
        if unused_fiber_nz > 0_u32
          errors << sprintf("Stray writes in unused fiber slots past slot #%d: %d non-zero bytes starting at 0x%08X",
            clamped_fibers, unused_fiber_nz, unused_fiber_first || 0_u32)
        end

        # 8. Audit Overflow Virtual Register Stack tail (overflow_ptr..0x01CFFFFF)
        ovf_cursor = overflow_ptr >= MM::REG_OVERFLOW_BASE ? overflow_ptr : MM::REG_OVERFLOW_BASE
        if ovf_cursor < MM::REG_OVERFLOW_LIMIT
          ovf_tail_nz, ovf_tail_first, _ = scan_range(rdram, ovf_cursor, ovf_cursor.to_i32, (MM::REG_OVERFLOW_LIMIT - ovf_cursor).to_i32)
          if ovf_tail_nz > 0_u32
            warnings << sprintf("Residual non-zero bytes above overflow_ptr (0x%08X): %d B starting at 0x%08X (normal if deep call unwound)",
              ovf_cursor, ovf_tail_nz, ovf_tail_first || 0_u32)
          end
        end

        # 9. Audit SPRAM guard band between REG_WINDOW_LIMIT (0x2F00) and MID_CANARY (0x3000)
        spram_guard_nz, spram_guard_first, _ = scan_range(spram, MM::SPRAM_BASE | 0x2F00_u32, 0x2F00, 0x0100)
        if spram_guard_nz > 0_u32
          errors << sprintf("SPRAM guard band (0x70002F00..0x70002FFF) touched: %d non-zero bytes at 0x%08X",
            spram_guard_nz, spram_guard_first || 0_u32)
        end

        # 10. Build complete 32 MB RDRAM + 16 KB SPRAM region occupancy table
        region_defs = [
          {"BIOS / Kernel", 0x00000000_u32, MM::TEXT_BASE, false},
          {".text (MIPS R5900)", MM::TEXT_BASE, MM::MIN_WRITABLE_PTR, false},
          {"Pre-.bss Guard Gap", MM::MIN_WRITABLE_PTR, MM::CLASS_PROP_BASE, true},
          {".bss (Globals/Periph/Panic)", MM::CLASS_PROP_BASE, MM::BSS_LIMIT, false},
          {"Splash / Reserved Gap", MM::SPLASH_VADDR, MM::MARK_STACK_BASE, false},
          {"GC Mark Worklist", MM::MARK_STACK_BASE, MM::MARK_STACK_LIMIT, false},
          {"Tier-1 Scratch Pool", MM::SCRATCH_BASE, MM::SCRATCH_LIMIT, false},
          {".pad IOP Runtime + Gap", MM::PAD_RUNTIME_VADDR, MM::RODATA_BASE, false},
          {".rodata + .data", MM::RODATA_BASE, MM::RODATA_LIMIT, false},
          {"GS GIF DMA Buffer", MM::GIF_DMA_PHYS_BASE, MM::GIF_DMA_PHYS_LIMIT, false},
          {"Managed GC Heap (Mapped)", MM::HEAP_BASE, heap_top >= MM::HEAP_BASE ? heap_top : MM::HEAP_BASE, false},
          {"Managed GC Heap (Unmapped Tail)", heap_top >= MM::HEAP_BASE ? heap_top : MM::HEAP_BASE, MM::HEAP_LIMIT, false},
          {"Overflow VReg Stack", MM::REG_OVERFLOW_BASE, MM::REG_OVERFLOW_LIMIT, false},
          {"Fiber Slots (64x32 KB)", MM::FIBER_SLOTS_BASE, MM::FIBER_SLOTS_LIMIT, false},
          {"Main EE Stack (1 MB)", MM::MAIN_STACK_BOTTOM, MM::RDRAM_LIMIT, false},
        ]

        regions = [] of RegionSummary
        region_defs.each do |(rname, rstart, rend, must_be_zero)|
          sz = rend > rstart ? (rend - rstart) : 0_u32
          nz, f_nz, l_nz = sz > 0_u32 ? scan_range(rdram, rstart, rstart.to_i32, sz.to_i32) : {0_u32, nil, nil}
          status = "OK"
          notes = ""
          if must_be_zero && nz > 0_u32
            status = "ERROR"
            notes = sprintf("Expected 0 bytes, found %d B at 0x%08X", nz, f_nz || 0_u32)
            if rname == "Pre-.bss Guard Gap"
              errors << "Stray writes in Pre-.bss Guard Gap (0x00280000..0x0029FFFF): #{nz} non-zero bytes"
            end
          elsif rname == ".text (MIPS R5900)" && elf_text_end > MM::TEXT_BASE
            tail_sz = (MM::MIN_WRITABLE_PTR - elf_text_end).to_i32
            t_nz, _, _ = tail_sz > 0 ? scan_range(rdram, elf_text_end, elf_text_end.to_i32, tail_sz) : {0_u32, nil, nil}
            notes = "ELF end=0x#{elf_text_end.to_s(16).upcase}, tail_nz=#{t_nz} B"
            if t_nz > 0_u32
              status = "ERROR"
              errors << "Stray writes in unmapped .text tail past 0x#{elf_text_end.to_s(16).upcase}: #{t_nz} B"
            end
          elsif rname == ".rodata + .data" && elf_rodata_end > MM::RODATA_BASE
            notes = "ELF .rodata end=0x#{elf_rodata_end.to_s(16).upcase}"
          elsif rname == "Main EE Stack (1 MB)"
            notes = "high-water=#{main_stack_used} B (lowest 0x#{main_stack_lowest.to_s(16).upcase})"
          elsif rname == "Fiber Slots (64x32 KB)"
            notes = "active_slots=#{fiber_count}, unused_nz=#{unused_fiber_nz} B"
          elsif rname == "Managed GC Heap (Mapped)"
            notes = "alive=#{heap_walk.alive_chunks} (#{heap_walk.alive_payload_bytes} B), freed=#{heap_walk.freed_chunks}"
            status = "ERROR" if heap_walk.corrupt_chunks > 0 || !heap_walk.free_list_valid
          elsif rname == "Managed GC Heap (Unmapped Tail)"
            if heap_walk.unmapped_tail_non_zero_bytes > 0_u32
              status = "ERROR"
              notes = sprintf("Stray write: %d B at 0x%08X", heap_walk.unmapped_tail_non_zero_bytes, heap_walk.unmapped_tail_first_addr || 0_u32)
            elsif heap_walk.rewound_poisoned_chunks > 0
              notes = sprintf("clean (0 stray B; %d rewound poisoned arena block(s), %d B)",
                heap_walk.rewound_poisoned_chunks, heap_walk.rewound_poisoned_bytes)
            else
              notes = "100% zero"
            end
          end

          regions << RegionSummary.new(
            name: rname,
            start_addr: rstart,
            end_addr: rend,
            size_bytes: sz,
            non_zero_bytes: nz,
            first_non_zero_addr: f_nz,
            last_non_zero_addr: l_nz,
            status: status,
            notes: notes
          )
        end

        # Add SPRAM region summary
        sp_nz, sp_first, sp_last = scan_range(spram, MM::SPRAM_BASE, 0, spram.size)
        regions << RegionSummary.new(
          name: "SPRAM (16 KB Fast RAM)",
          start_addr: MM::SPRAM_BASE,
          end_addr: MM::SPRAM_BASE + MM::SPRAM_SIZE,
          size_bytes: MM::SPRAM_SIZE,
          non_zero_bytes: sp_nz,
          first_non_zero_addr: sp_first,
          last_non_zero_addr: sp_last,
          status: (canaries_valid && spram_guard_nz == 0_u32) ? "OK" : "ERROR",
          notes: sprintf("active_vregs=%d, guard_nz=%d B",
            active_reg_end > reg_base ? ((active_reg_end - reg_base) // 4) : 0, spram_guard_nz)
        )

        AuditReport.new(
          label: label,
          rdram_size: rdram.size,
          spram_size: spram.size,
          frame_counter: frame_counter,
          primary_canary: primary_canary,
          mid_canary: mid_canary,
          end_canary: end_canary,
          scratch_canary: scratch_canary,
          stack_canary: stack_canary,
          canaries_valid: canaries_valid,
          heap_top: heap_top,
          scratch_ptr: scratch_ptr,
          post_init_mark: post_init_mark,
          overflow_ptr: overflow_ptr,
          active_reg_end: active_reg_end,
          gc_cycles: gc_cycles,
          gc_total_bytes: gc_total_bytes,
          free_bytes: free_bytes,
          explicit_allocs: explicit_allocs,
          fiber_count: fiber_count,
          context_depth: context_depth,
          panic_buf_clean: panic_clean,
          panic_buf_text: panic_text,
          text_matches_elf: text_matches,
          text_mismatch_bytes: text_mismatches,
          rodata_matches_elf: rodata_matches,
          rodata_mismatch_bytes: rodata_mismatches,
          main_stack_used_bytes: main_stack_used,
          main_stack_lowest_addr: main_stack_lowest,
          unused_fiber_slots_non_zero: unused_fiber_nz,
          regions: regions,
          heap_walk: heap_walk,
          errors: errors,
          warnings: warnings
        )
      end

      # Walks every 16-byte chunk header in [HEAP_BASE, heap_top), validates the free-list chain
      # and freed payload poisoning (0xDEADDEAD), and scans [heap_top, HEAP_LIMIT) for stray writes.
      def self.walk_managed_heap(
        rdram : Bytes,
        heap_top : UInt32,
        free_list_head : UInt32,
        spram_free_bytes : UInt32,
      ) : HeapWalkReport
        errors = [] of String
        effective_top = heap_top >= MM::HEAP_BASE ? ::Math.min(heap_top, MM::HEAP_LIMIT) : MM::HEAP_BASE
        mapped = effective_top - MM::HEAP_BASE

        alive = 0
        marked = 0
        freed = 0
        corrupt = 0
        alive_bytes = 0_u64
        freed_bytes = 0_u64
        header_bytes = 0_u64
        unpoisoned_words = 0

        tag_counts = Hash(UInt32, Int32).new(0)
        tag_bytes = Hash(UInt32, UInt64).new(0_u64)

        cursor = MM::HEAP_BASE
        while cursor + OL::HEADER_BYTES.to_u32 <= effective_top && cursor.to_i32 + 16 <= rdram.size
          magic = read_u32(rdram, cursor.to_i32)
          payload_sz = read_u32(rdram, cursor.to_i32 + 4)
          flags_tag = read_u32(rdram, cursor.to_i32 + 8)
          payload_ptr = cursor + OL::HEADER_BYTES.to_u32

          valid_magic = (magic == OL::MAGIC_ALIVE || magic == OL::MAGIC_MARKED || magic == OL::MAGIC_FREED)
          if !valid_magic || payload_sz == 0_u32 || (payload_sz & 15_u32) != 0_u32 || payload_ptr + payload_sz > effective_top
            corrupt += 1
            errors << sprintf("Corrupt heap chunk header at 0x%08X: magic=0x%08X payload_sz=%d (0x%08X) heap_top=0x%08X",
              cursor, magic, payload_sz, payload_sz, effective_top)
            break
          end

          header_bytes += OL::HEADER_BYTES.to_u64
          if magic == OL::MAGIC_FREED
            freed += 1
            freed_bytes += payload_sz.to_u64
            # Verify freed payload words are poisoned with DEAD_PAYLOAD_POISON (0xDEADDEAD)
            w_off = payload_ptr.to_i32
            w_end = (payload_ptr + payload_sz).to_i32
            while w_off + 4 <= w_end && w_off + 4 <= rdram.size
              if read_u32(rdram, w_off) != MM::DEAD_PAYLOAD_POISON
                unpoisoned_words += 1
              end
              w_off += 4
            end
          else
            if magic == OL::MAGIC_MARKED
              marked += 1
            else
              alive += 1
            end
            alive_bytes += payload_sz.to_u64
            tag_counts[flags_tag] += 1
            tag_bytes[flags_tag] += payload_sz.to_u64
          end

          cursor = payload_ptr + payload_sz
        end

        if corrupt == 0 && cursor != effective_top
          errors << sprintf("Heap chunk walk ended at 0x%08X instead of heap_top 0x%08X", cursor, effective_top)
        end

        # Validate coalesced free-list chain from SPRAM_FREE_LIST_HEAD
        fl_nodes = 0
        fl_bytes = 0_u64
        fl_valid = true
        visited = Set(UInt32).new
        fl_cur = free_list_head
        while fl_cur != 0_u32
          if fl_cur < MM::HEAP_BASE + 16_u32 || fl_cur >= effective_top || (fl_cur & 15_u32) != 0_u32
            fl_valid = false
            errors << sprintf("Free-list pointer out of bounds or unaligned: 0x%08X", fl_cur)
            break
          end
          if visited.includes?(fl_cur)
            fl_valid = false
            errors << sprintf("Free-list cycle detected at 0x%08X", fl_cur)
            break
          end
          visited << fl_cur

          hdr_addr = fl_cur - 16_u32
          f_magic = read_u32(rdram, hdr_addr.to_i32)
          f_sz = read_u32(rdram, hdr_addr.to_i32 + 4)
          f_next = read_u32(rdram, hdr_addr.to_i32 + 8)
          if f_magic != OL::MAGIC_FREED
            fl_valid = false
            errors << sprintf("Free-list node at 0x%08X does not have MAGIC_FREED (got 0x%08X)", fl_cur, f_magic)
            break
          end
          fl_nodes += 1
          fl_bytes += f_sz.to_u64
          fl_cur = f_next
        end

        # Note: SPRAM_FREE_BYTES tracks payload + split-header accounting; check exact match against free-list payload/total
        # Allow exact match with fl_bytes OR fl_bytes + (fl_nodes * 16) depending on coalesced accounting; flag large divergence.
        if fl_valid && spram_free_bytes != 0_u32 && fl_bytes != spram_free_bytes.to_u64 && (fl_bytes + fl_nodes.to_u64 * 16_u64) != spram_free_bytes.to_u64
          # Still verify exact equality against total freed payload/headers in walk
          if freed_bytes != spram_free_bytes.to_u64 && (freed_bytes + freed.to_u64 * 16_u64) != spram_free_bytes.to_u64
            fl_valid = false
            errors << sprintf("Free-list accounting mismatch: walk=%d B (%d nodes), freed_chunks=%d B (%d chunks), SPRAM_FREE_BYTES=%d B",
              fl_bytes, fl_nodes, freed_bytes, freed, spram_free_bytes)
          end
        end

        if unpoisoned_words > 0
          errors << "Found #{unpoisoned_words} unpoisoned 32-bit word(s) inside MAGIC_FREED chunks (expected 0xDEADDEAD)"
        end

        # Walk any intact rewound poisoned arena blocks immediately above `effective_top`
        # (left by Citrine_ContextClear / Citrine_GCCycle with MAGIC_FREED + 0xDEADDEAD for UAF trapping).
        rewound_chunks = 0
        rewound_bytes = 0_u32
        tail_scan_start = effective_top
        while tail_scan_start + 16_u32 <= MM::HEAP_LIMIT && tail_scan_start.to_i32 + 16 <= rdram.size
          r_magic = read_u32(rdram, tail_scan_start.to_i32)
          break unless r_magic == OL::MAGIC_FREED
          r_sz = read_u32(rdram, tail_scan_start.to_i32 + 4)
          break if r_sz == 0_u32 || (r_sz & 15_u32) != 0_u32 || tail_scan_start + 16_u32 + r_sz > MM::HEAP_LIMIT
          # Verify every payload word of the rewound block is strictly 0xDEADDEAD
          all_poisoned = true
          pw = (tail_scan_start + 16_u32).to_i32
          pw_end = (tail_scan_start + 16_u32 + r_sz).to_i32
          while pw + 4 <= pw_end && pw + 4 <= rdram.size
            if read_u32(rdram, pw) != MM::DEAD_PAYLOAD_POISON
              all_poisoned = false
              break
            end
            pw += 4
          end
          break unless all_poisoned
          rewound_chunks += 1
          rewound_bytes += 16_u32 + r_sz
          tail_scan_start += 16_u32 + r_sz
        end

        # Scan entire remaining unmapped heap tail [tail_scan_start, HEAP_LIMIT) — MUST be 100% zero!
        tail_len = MM::HEAP_LIMIT > tail_scan_start ? (MM::HEAP_LIMIT - tail_scan_start).to_i32 : 0
        tail_nz, tail_first, _ = tail_len > 0 ? scan_range(rdram, tail_scan_start, tail_scan_start.to_i32, tail_len) : {0_u32, nil, nil}
        if tail_nz > 0_u32
          errors << sprintf("Stray writes detected in unmapped GC heap tail [0x%08X..0x%08X): %d non-zero bytes starting at 0x%08X",
            tail_scan_start, MM::HEAP_LIMIT, tail_nz, tail_first || 0_u32)
        end

        histogram = tag_counts.keys.sort_by { |k| -tag_bytes[k].to_i64 }.map do |ft|
          HeapTagStats.new(
            tag_hex: sprintf("0x%08X", ft),
            raw_flags_tag: ft,
            is_atomic: (ft & OL::FLAG_NO_SCAN) != 0_u32,
            is_explicit: (ft & OL::FLAG_EXPLICIT_MALLOC) != 0_u32,
            is_struct: (ft & OL::FLAG_IS_STRUCT) != 0_u32,
            chunk_count: tag_counts[ft],
            payload_bytes: tag_bytes[ft]
          )
        end

        HeapWalkReport.new(
          heap_base: MM::HEAP_BASE,
          heap_top: effective_top,
          mapped_bytes: mapped,
          alive_chunks: alive,
          marked_chunks: marked,
          freed_chunks: freed,
          corrupt_chunks: corrupt,
          alive_payload_bytes: alive_bytes,
          freed_payload_bytes: freed_bytes,
          header_overhead_bytes: header_bytes,
          free_list_head: free_list_head,
          free_list_nodes: fl_nodes,
          free_list_walk_bytes: fl_bytes,
          free_list_spram_bytes: spram_free_bytes,
          free_list_valid: fl_valid,
          unpoisoned_freed_words: unpoisoned_words,
          rewound_poisoned_chunks: rewound_chunks,
          rewound_poisoned_bytes: rewound_bytes,
          unmapped_tail_non_zero_bytes: tail_nz,
          unmapped_tail_first_addr: tail_first,
          tag_histogram: histogram,
          errors: errors
        )
      end

      # Compares two audited snapshots (early vs late) to detect monotonic memory leaks or stack/heap drift.
      def self.diff(
        early : AuditReport,
        late : AuditReport,
        max_allowed_live_growth_bytes : Int64 = 0_i64,
        max_allowed_heap_top_growth_bytes : Int64 = 0_i64,
      ) : SnapshotDiffReport
        f_delta = late.frame_counter.to_i64 - early.frame_counter.to_i64
        ht_delta = late.heap_top.to_i64 - early.heap_top.to_i64
        ac_delta = late.heap_walk.alive_chunks.to_i64 - early.heap_walk.alive_chunks.to_i64
        ap_delta = late.heap_walk.alive_payload_bytes.to_i64 - early.heap_walk.alive_payload_bytes.to_i64
        tot_delta = late.gc_total_bytes.to_i64 - early.gc_total_bytes.to_i64
        gc_delta = late.gc_cycles.to_i64 - early.gc_cycles.to_i64
        exp_delta = late.explicit_allocs.to_i64 - early.explicit_allocs.to_i64
        stk_delta = late.main_stack_used_bytes.to_i64 - early.main_stack_used_bytes.to_i64
        tail_delta = late.heap_walk.unmapped_tail_non_zero_bytes.to_i64 - early.heap_walk.unmapped_tail_non_zero_bytes.to_i64
        bpf = f_delta > 0 ? (tot_delta.to_f64 / f_delta.to_f64) : 0.0

        early_tags = early.heap_walk.tag_histogram.each_with_object({} of String => HeapTagStats) { |h, m| m[h.tag_hex] = h }
        late_tags = late.heap_walk.tag_histogram.each_with_object({} of String => HeapTagStats) { |h, m| m[h.tag_hex] = h }
        all_keys = (early_tags.keys + late_tags.keys).uniq.sort

        tag_deltas = [] of TagDelta
        all_keys.each do |k|
          ec = early_tags[k]?.try(&.chunk_count.to_i64) || 0_i64
          lc = late_tags[k]?.try(&.chunk_count.to_i64) || 0_i64
          eb = early_tags[k]?.try(&.payload_bytes.to_i64) || 0_i64
          lb = late_tags[k]?.try(&.payload_bytes.to_i64) || 0_i64
          if lc != ec || lb != eb
            tag_deltas << TagDelta.new(k, lc - ec, lb - eb)
          end
        end

        anomalies = [] of String
        if f_delta <= 0
          anomalies << "Frame counter did not advance between #{early.label} (#{early.frame_counter}) and #{late.label} (#{late.frame_counter}) — possible hang/freeze"
        end
        if ht_delta > max_allowed_heap_top_growth_bytes
          anomalies << "Heap top grew by +#{ht_delta} B between #{early.label} and #{late.label} (limit: #{max_allowed_heap_top_growth_bytes} B)"
        end
        if ap_delta > max_allowed_live_growth_bytes
          anomalies << "Live heap payload grew by +#{ap_delta} B (+#{ac_delta} chunks) between #{early.label} and #{late.label} (limit: #{max_allowed_live_growth_bytes} B)"
        end
        if exp_delta != 0
          anomalies << "Explicit Pointer.malloc count drifted by #{exp_delta > 0 ? "+#{exp_delta}" : exp_delta.to_s} (#{early.explicit_allocs} -> #{late.explicit_allocs})"
        end
        if tail_delta > 0
          anomalies << "Unmapped heap tail gained +#{tail_delta} non-zero bytes"
        end

        SnapshotDiffReport.new(
          early_label: early.label,
          late_label: late.label,
          frame_delta: f_delta,
          heap_top_delta: ht_delta,
          alive_chunks_delta: ac_delta,
          alive_payload_delta: ap_delta,
          gc_total_bytes_delta: tot_delta,
          gc_cycles_delta: gc_delta,
          explicit_allocs_delta: exp_delta,
          stack_used_delta: stk_delta,
          unmapped_tail_delta: tail_delta,
          bytes_per_frame: bpf,
          tag_deltas: tag_deltas,
          anomalies: anomalies
        )
      end
    end
  end
end
