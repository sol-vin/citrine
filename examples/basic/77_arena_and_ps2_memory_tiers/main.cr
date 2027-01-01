# ==============================================================================
# Basic 77 — `arena` Scoped Memory Pools & PS2 3-Tier Memory Architecture
# Section 11: PS2 Memory, Overlays & Coprocessors (Console-Only)
# ==============================================================================
# The PlayStation 2 Emotion Engine provides 32 MB RDRAM + 16 KB Scratchpad RAM.
# Citrine organizes dynamic memory into 3 deterministic tiers:
#   - Tier 1: Per-frame Scratch Pool (`0x00400000`, 512 KB, `@[ScratchOnly]`)
#   - Tier 2: Scoped `arena do ... end` VM Contexts (0 B survivor leaks on exit!)
#   - Tier 3: Unified 18 MB Managed Mark-Sweep Heap (`0x00A00000..0x01C00000`)

require "citrine/system"

@[ScratchOnly]
struct TransientSample
  getter tick : Int32
  getter energy : Int32

  def initialize(@tick : Int32, @energy : Int32)
  end
end

# Warm up baseline heap watermark before running 16 scoped `arena` passes
baseline_live = System.live_heap_bytes
accumulated_digest = 0

i = 0
while i < 16
  pass_sum = arena(:packet_decode) do
    words = [] of String
    j = 0
    while j < 8
      s = TransientSample.new(i, (j + 1) * 10)
      words << "pkt_#{s.tick}_#{s.energy}"
      j += 1
    end
    # Only the integer return value escapes; all temporary Strings & Arrays
    # allocated inside `arena` are reclaimed deterministically on block exit!
    words.size * 100 + i
  end
  accumulated_digest += pass_sum
  i += 1
end

after_live = System.live_heap_bytes
heap_delta = after_live - baseline_live

# Scoped raw unmanaged `Pointer(Int32).open` RAII block
raii_sum = Pointer(Int32).open(8) do |ptr|
  k = 0
  while k < 8
    ptr[k] = (k + 1) * 5
    k += 1
  end
  ptr[0] + ptr[3] + ptr[7]
end

puts "[77_arena_and_ps2_memory_tiers] arena_digest=#{accumulated_digest} baseline_live=#{baseline_live} after_live=#{after_live} delta=#{heap_delta}"
puts "[77_arena_and_ps2_memory_tiers] raii_ptr_sum=#{raii_sum} mapped_heap=#{System.mapped_heap_bytes} gc_cycles=#{System.gc_cycles}"
