# ==============================================================================
# Basic 22 — `unless` Expression
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> unless
# ==============================================================================
# `unless` executes its body only when the condition is falsey (the inverse of
# `if`), supporting both block `unless ... else ... end` and trailing suffix form.

DISC_TRAY_OPEN = false
DMA_BUSY       = false

# === FEATURE: Block `unless` and Suffix `unless` Guards ===
drive_state = unless DISC_TRAY_OPEN
  "SPINDLE_READY"
else
  "TRAY_EJECTED"
end

dma_action = "WAIT"
dma_action = "KICK_GIF_PACKET" unless DMA_BUSY

puts "[22_unless_expression] drive_state: #{drive_state}"
puts "[22_unless_expression] suffix unless action: #{dma_action}"
