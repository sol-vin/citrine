# ==============================================================================
# Basic 49 — Captured Blocks and Lexical Closures
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Capturing Blocks & Closures
# ==============================================================================
# Prefixing the last parameter with `&block : In -> Out` captures a block as a
# `Proc` object that can be stored, forwarded, and closed over outer local state.

GAIN_MULTIPLIER =  3
INPUT_SAMPLE    = 14

# === FEATURE: `&block` Capture, Forwarding, and Lexical Variable Closure ===
def apply_filter(sample : Int32, &transform : Int32 -> Int32) : Int32
  transform.call(sample)
end

def forward_filter(sample : Int32, &transform : Int32 -> Int32) : Int32
  apply_filter(sample, &transform)
end

invocation_count = 0
amplified = forward_filter(INPUT_SAMPLE) do |val|
  invocation_count += 1 # Mutates outer local variable captured by lexical closure!
  val * GAIN_MULTIPLIER
end

puts "[49_captured_blocks_and_closures] Amplified sample: #{amplified}"
puts "[49_captured_blocks_and_closures] Captured closure count: #{invocation_count}"
