# ==============================================================================
# Basic 25 — `until` Loop
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> until
# ==============================================================================
# `until` repeats its body as long as its condition evaluates to falsey, stopping
# the moment the condition becomes truthy.

FIFO_TARGET_QWORDS = 16
BURST_TRANSFER_QWC =  4

# === FEATURE: `until` Loop Terminating When Condition Becomes Truthy ===
transferred_qwc = 0
burst_count = 0

until transferred_qwc >= FIFO_TARGET_QWORDS
  transferred_qwc += BURST_TRANSFER_QWC
  burst_count += 1
end

puts "[25_until_loop] Transferred QWC: #{transferred_qwc} in #{burst_count} DMA bursts"
