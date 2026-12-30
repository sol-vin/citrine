# ==============================================================================
# Basic 24 — `while`, `break`, and `next`
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> while / break / next
# ==============================================================================
# `while` repeats its body while its condition remains truthy. Inside the loop:
# - `next` immediately advances to the next iteration.
# - `break` terminates the loop early.

START_SECTOR    =  1
MAX_SCAN_SECTOR = 10
SKIP_BAD_SECTOR =  3
TARGET_SECTOR   =  6
SECTOR_STEP     =  1

# === FEATURE: `while` Loop Control with `next` and `break` ===
cursor = START_SECTOR
visited_sum = 0

while cursor <= MAX_SCAN_SECTOR
  current = cursor
  cursor += SECTOR_STEP

  if current == SKIP_BAD_SECTOR
    puts "[24_while_break_next] Skipping reserved sector #{current} via `next`"
    next
  end

  visited_sum += current

  if current == TARGET_SECTOR
    puts "[24_while_break_next] Reached target sector #{current}; stopping via `break`"
    break
  end
end

puts "[24_while_break_next] Sum of visited sectors (1+2+4+5+6): #{visited_sum}"
