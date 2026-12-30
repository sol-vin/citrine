# ==============================================================================
# Basic 20 — `if` Expression
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> if
# ==============================================================================
# `if` / `elsif` / `else` is an expression that returns the value of whichever
# branch executes. Crystal also supports trailing suffix `if` and ternary `? :`.

NTSC_TARGET_FPS  = 60
PAL_TARGET_FPS   = 50
MEASURED_FPS     = 60
MIN_PLAYABLE_FPS = 30

# === FEATURE: `if` / `elsif` / `else` Value Expression, Suffix `if`, & Ternary ===
timing_grade = if MEASURED_FPS >= NTSC_TARGET_FPS
                 "LOCKED_60_NTSC"
               elsif MEASURED_FPS >= PAL_TARGET_FPS
                 "LOCKED_50_PAL"
               else
                 "SUB_REFRESH"
               end

playable_note = "Below minimum"
playable_note = "Frame budget healthy" if MEASURED_FPS >= MIN_PLAYABLE_FPS

vsync_badge = (MEASURED_FPS == NTSC_TARGET_FPS) ? "VSYNC_OK" : "VSYNC_DRIFT"

puts "[20_if_expression] timing_grade: #{timing_grade}"
puts "[20_if_expression] suffix if note: #{playable_note}"
puts "[20_if_expression] ternary badge: #{vsync_badge}"
