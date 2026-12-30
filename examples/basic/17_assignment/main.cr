# ==============================================================================
# Basic 17 — Assignment
# Crystal 1.22 Book: Syntax and Semantics -> Assignment
# ==============================================================================
# Crystal supports single `=`, parallel multi-assignment `a, b = x, y`, in-place
# variable swapping `a, b = b, a`, compound arithmetic `+=`, and lazy `||=`.

INITIAL_SCORE      = 1_000
STAGE_CLEAR_BONUS  =   250
PRIMARY_BUFFER_ID  =     0
BACK_BUFFER_ID     =     1
DEFAULT_SAVE_LABEL = "SLOT_A"

# === FEATURE: Single, Parallel, Swap, Compound (`+=`), and Lazy (`||=`) Assignment ===
score = INITIAL_SCORE
score += STAGE_CLEAR_BONUS

front_buffer, back_buffer = PRIMARY_BUFFER_ID, BACK_BUFFER_ID
front_buffer, back_buffer = back_buffer, front_buffer # Atomic swap without a temp variable

active_label = nil
active_label ||= DEFAULT_SAVE_LABEL # Assigns only because `active_label` is falsey (`nil`)

puts "[17_assignment] Compound score (+=): #{score}"
puts "[17_assignment] Swapped buffers: front=#{front_buffer}, back=#{back_buffer}"
puts "[17_assignment] Lazy initialized label (||=): #{active_label}"
