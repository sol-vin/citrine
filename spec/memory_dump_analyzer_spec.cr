require "./spec_helper"
require "../src/citrine/debugger/memory_dump_analyzer"

private def write_u32_le(buf : Bytes, addr : UInt32, val : UInt32)
  IO::ByteFormat::LittleEndian.encode(val, buf[addr.to_i32, 4])
end

private alias TestMM = Citrine::Runtime::MemoryMap
private alias TestOL = Citrine::Runtime::ObjectLayout

private def build_synthetic_ps2_dump(frame_counter : UInt32 = 120_u32, extra_chunks : Int32 = 0) : Tuple(Bytes, Bytes)
  rdram = Bytes.new(TestMM::RDRAM_LIMIT.to_i32, 0_u8)
  spram = Bytes.new(TestMM::SPRAM_SIZE.to_i32, 0_u8)

  # 5 Hardware Canaries
  write_u32_le(spram, TestMM::SPRAM_PRIMARY_CANARY.to_u32, TestMM::PRIMARY_CANARY_MAGIC)
  write_u32_le(spram, TestMM::SPRAM_MID_CANARY.to_u32, TestMM::MID_CANARY_MAGIC)
  write_u32_le(spram, TestMM::SPRAM_END_CANARY.to_u32, TestMM::END_CANARY_MAGIC)
  write_u32_le(rdram, TestMM::SCRATCH_CANARY_ADDR, TestMM::SCRATCH_CANARY_MAGIC)
  write_u32_le(rdram, TestMM::MAIN_STACK_BOTTOM, TestMM::STACK_CANARY_MAGIC)

  # Control words
  write_u32_le(spram, TestMM::SPRAM_FRAME_COUNTER.to_u32, frame_counter)
  write_u32_le(spram, TestMM::SPRAM_SCRATCH_PTR.to_u32, TestMM::SCRATCH_BASE + 128_u32)
  write_u32_le(spram, TestMM::SPRAM_POST_INIT_MARK.to_u32, TestMM::SCRATCH_BASE + 128_u32)
  write_u32_le(spram, TestMM::SPRAM_OVERFLOW_PTR.to_u32, TestMM::REG_OVERFLOW_BASE)
  write_u32_le(spram, TestMM::SPRAM_ACTIVE_REG_END.to_u32, (TestMM::SPRAM_BASE | TestMM::SPRAM_REG_WINDOW_BASE.to_u32) + 256_u32)
  write_u32_le(spram, TestMM::SPRAM_FIBER_COUNT.to_u32, 1_u32)
  write_u32_le(spram, TestMM::SPRAM_EXPLICIT_ALLOCS.to_u32, 2_u32)

  # Simulate active stack words near top of stack
  write_u32_le(rdram, TestMM::MAIN_STACK_TOP - 64_u32, 0x00100200_u32)

  # Populate 2 alive chunks + 1 poisoned freed chunk + optional extra chunks in Managed Heap
  cursor = TestMM::HEAP_BASE
  # Chunk 0: Alive explicit atomic buffer (64B)
  write_u32_le(rdram, cursor, TestOL::MAGIC_ALIVE)
  write_u32_le(rdram, cursor + 4_u32, 64_u32)
  write_u32_le(rdram, cursor + 8_u32, TestOL::FLAG_NO_SCAN | TestOL::FLAG_EXPLICIT_MALLOC | 0xF008_u32)
  write_u32_le(rdram, cursor + 12_u32, 64_u32)
  cursor += 16_u32 + 64_u32

  # Chunk 1: Freed & poisoned chunk (32B) on free-list
  freed_payload_ptr = cursor + 16_u32
  write_u32_le(rdram, cursor, TestOL::MAGIC_FREED)
  write_u32_le(rdram, cursor + 4_u32, 32_u32)
  write_u32_le(rdram, cursor + 8_u32, 0_u32) # next_free = nil
  write_u32_le(rdram, cursor + 12_u32, 0_u32)
  8.times { |w| write_u32_le(rdram, freed_payload_ptr + (w * 4).to_u32, TestMM::DEAD_PAYLOAD_POISON) }
  cursor += 16_u32 + 32_u32

  # Chunk 2: Alive Crystal object (48B)
  write_u32_le(rdram, cursor, TestOL::MAGIC_ALIVE)
  write_u32_le(rdram, cursor + 4_u32, 48_u32)
  write_u32_le(rdram, cursor + 8_u32, 0x00000012_u32)
  write_u32_le(rdram, cursor + 12_u32, 12_u32)
  cursor += 16_u32 + 48_u32

  extra_chunks.times do
    write_u32_le(rdram, cursor, TestOL::MAGIC_ALIVE)
    write_u32_le(rdram, cursor + 4_u32, 32_u32)
    write_u32_le(rdram, cursor + 8_u32, 0x00000099_u32)
    write_u32_le(rdram, cursor + 12_u32, 8_u32)
    cursor += 16_u32 + 32_u32
  end

  write_u32_le(spram, TestMM::SPRAM_HEAP_TOP.to_u32, cursor)
  write_u32_le(spram, TestMM::SPRAM_FREE_LIST_HEAD.to_u32, freed_payload_ptr)
  write_u32_le(spram, TestMM::SPRAM_FREE_BYTES.to_u32, 32_u32)
  write_u32_le(spram, TestMM::SPRAM_GC_TOTAL_BYTES.to_u32, (cursor - TestMM::HEAP_BASE))

  {rdram, spram}
end

describe "Citrine::Debugger::MemoryDumpAnalyzer (32 MB RDRAM + 16 KB SPRAM Forensics)" do
  it "passes a clean synthetic 32 MB RDRAM + 16 KB SPRAM dump and produces exact chunk/region metrics" do
    rdram, spram = build_synthetic_ps2_dump(frame_counter: 600_u32)
    rep = Citrine::Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: "clean_t0")

    rep.valid?.should be_true
    rep.canaries_valid.should be_true
    rep.panic_buf_clean.should be_true
    rep.heap_walk.alive_chunks.should eq(2)
    rep.heap_walk.freed_chunks.should eq(1)
    rep.heap_walk.corrupt_chunks.should eq(0)
    rep.heap_walk.free_list_valid.should be_true
    rep.heap_walk.unpoisoned_freed_words.should eq(0)
    rep.heap_walk.unmapped_tail_non_zero_bytes.should eq(0_u32)
    rep.to_markdown.should contain("PASS (0 errors)")
  end

  it "detects stray writes past heap_top into unmapped RDRAM" do
    rdram, spram = build_synthetic_ps2_dump
    # Write 1 stray byte 4 KB past heap_top
    rdram[0x00A05000] = 0xAA_u8

    rep = Citrine::Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: "stray_tail")
    rep.valid?.should be_false
    rep.heap_walk.unmapped_tail_non_zero_bytes.should eq(1_u32)
    rep.errors.any? { |e| e.includes?("unmapped GC heap tail") }.should be_true
  end

  it "detects corrupted hardware canaries and corrupted heap chunk headers" do
    rdram, spram = build_synthetic_ps2_dump
    write_u32_le(rdram, Citrine::Runtime::MemoryMap::SCRATCH_CANARY_ADDR, 0x11223344_u32)
    write_u32_le(rdram, Citrine::Runtime::MemoryMap::HEAP_BASE, 0xBAD0BEEF_u32)

    rep = Citrine::Debugger::MemoryDumpAnalyzer.analyze(rdram, spram, label: "corrupt")
    rep.valid?.should be_false
    rep.canaries_valid.should be_false
    rep.heap_walk.corrupt_chunks.should eq(1)
  end

  it "detects monotonic heap growth and frame stalls in multi-snapshot diffs" do
    r0, s0 = build_synthetic_ps2_dump(frame_counter: 300_u32, extra_chunks: 0)
    r1, s1 = build_synthetic_ps2_dump(frame_counter: 600_u32, extra_chunks: 0)
    r2, s2 = build_synthetic_ps2_dump(frame_counter: 600_u32, extra_chunks: 3)

    rep0 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r0, s0, label: "t0")
    rep1 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r1, s1, label: "t1")
    rep2 = Citrine::Debugger::MemoryDumpAnalyzer.analyze(r2, s2, label: "t2")

    clean_diff = Citrine::Debugger::MemoryDumpAnalyzer.diff(rep0, rep1)
    clean_diff.leak_free?.should be_true
    clean_diff.heap_top_delta.should eq(0_i64)

    leaky_diff = Citrine::Debugger::MemoryDumpAnalyzer.diff(rep1, rep2)
    leaky_diff.leak_free?.should be_false
    leaky_diff.alive_chunks_delta.should eq(3_i64)
    leaky_diff.anomalies.any? { |a| a.includes?("Frame counter did not advance") }.should be_true
    leaky_diff.anomalies.any? { |a| a.includes?("Heap top grew") }.should be_true
  end
end
