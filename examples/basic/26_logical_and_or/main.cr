# ==============================================================================
# Basic 26 — Logical `&&` and `||`
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> && / ||
# ==============================================================================
# `&&` and `||` perform short-circuit evaluation and return the actual operand
# value that decided the outcome (not merely a coerced `Bool`):
# - `a && b` returns `a` if `a` is falsey; otherwise evaluates and returns `b`.
# - `a || b` returns `a` if `a` is truthy; otherwise evaluates and returns `b`.

FALLBACK_DRIVER_NAME = "IOP_PADMAN_DEFAULT"
ACTIVE_PORT_READY    = true
READY_BADGE          = "PAD_ONLINE"

# === FEATURE: Short-Circuit `&&` and `||` Value Evaluation ===
custom_driver : String? = nil
selected_driver = custom_driver || FALLBACK_DRIVER_NAME
port_banner = ACTIVE_PORT_READY && READY_BADGE

puts "[26_logical_and_or] nil || FALLBACK_DRIVER_NAME => #{selected_driver}"
puts "[26_logical_and_or] true && READY_BADGE => #{port_banner}"
