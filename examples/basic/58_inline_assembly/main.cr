# ==============================================================================
# Basic 58 — Inline MIPS R5900 Assembly (`asm`)
# Crystal 1.22 Book: Syntax and Semantics -> Low-level primitives -> asm
# ==============================================================================
# `asm("...")` embeds raw target machine instructions directly into the generated
# code stream. On PlayStation 2, Citrine assembles MIPS R5900 instructions at
# compile time and returns the `$v0` register result.

EXPECTED_ASM_SUM = 42

# === FEATURE: Inline MIPS R5900 Emotion Engine `asm("...")` ===
computed_v0 = asm("
  addiu $t0, $zero, 19
  addiu $t1, $zero, 23
  addu  $v0, $t0, $t1
")

puts "[58_inline_assembly] MIPS R5900 $v0 result (19 + 23): #{computed_v0}"
puts "[58_inline_assembly] Matches expected #{EXPECTED_ASM_SUM}?: #{computed_v0 == EXPECTED_ASM_SUM}"
