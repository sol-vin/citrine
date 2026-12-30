# ==============================================================================
# Basic 48 — Blocks and `yield`
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Blocks and Procs (yield)
# ==============================================================================
# Methods can invoke an inline caller block (`do ... end` or `{ ... }`) via
# `yield`, which is inlined directly at compile time with zero closure allocation.

PASS_SHADOW   =  1
PASS_GEOMETRY =  2
PASS_POSTFX   =  3
WEIGHT_SCALE  = 10

# === FEATURE: Passing Inline Blocks & Invoking Them via `yield` ===
def each_render_stage(&)
  yield PASS_SHADOW
  yield PASS_GEOMETRY
  yield PASS_POSTFX
end

weighted_sum = 0
each_render_stage do |stage_index|
  weighted_sum += stage_index * WEIGHT_SCALE
end

puts "[48_blocks_and_yield] Inlined block weighted sum (10+20+30): #{weighted_sum}"
