# ==============================================================================
# Basic 01 — The Program
# Crystal 1.22 Book: Syntax and Semantics -> The Program
# ==============================================================================
# A Crystal program starts executing directly from top-level expressions—no
# mandatory `main()` wrapper class or ceremony is required. On Citrine PS2,
# `puts` writes formatted lines directly to the Emotion Engine debug terminal.

CONSOLE_NAME    = "Sony PlayStation 2"
CPU_CORE_NAME   = "MIPS R5900 Emotion Engine"
CPU_CLOCK_MHZ   = 294
NTSC_REFRESH_HZ =  60

# === FEATURE: Top-Level Program Execution & Debug Terminal Output ===
# Expressions at file scope run sequentially as soon as the ELF boots.
puts "[01_the_program] Booting Crystal on #{CONSOLE_NAME}"
puts "[01_the_program] Processor: #{CPU_CORE_NAME} @ #{CPU_CLOCK_MHZ} MHz"
puts "[01_the_program] Target refresh rate: #{NTSC_REFRESH_HZ} Hz"
