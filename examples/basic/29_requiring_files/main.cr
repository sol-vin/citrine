# ==============================================================================
# Basic 29 — Requiring Files
# Crystal 1.22 Book: Syntax and Semantics -> Requiring Files
# ==============================================================================
# `require "./filename"` loads another `.cr` source file relative to the current
# file's directory once at compile time (repeated requires of the same file are
# automatically deduplicated).

# === FEATURE: Relative File Inclusion via `require "./..."` ===
require "./frame_budget"
require "./frame_budget" # Deduplicated automatically by the compiler

SIMULATION_COST_US = 4_200
remaining_budget_us = FRAME_BUDGET_US - SIMULATION_COST_US

puts "[29_requiring_files] Loaded FRAME_BUDGET_US: #{FRAME_BUDGET_US} us"
puts "[29_requiring_files] Remaining headroom: #{remaining_budget_us} us"
