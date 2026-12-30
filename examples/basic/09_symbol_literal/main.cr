# ==============================================================================
# Basic 09 — Symbol Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Symbol
# ==============================================================================
# A `Symbol` literal begins with a colon (`:ready`) and represents a lightweight,
# compile-time interned identifier compared by integer identity rather than
# character-by-character string scanning.

# === FEATURE: Interned `:symbol` Literals & Fast Identity Equality ===
INITIAL_STATE = :booting
READY_STATE   = :streaming
QUOTED_SYMBOL = :"memory_card_0"

same_identity = (READY_STATE == :streaming)
different_identity = (INITIAL_STATE == READY_STATE)

puts "[09_symbol_literal] INITIAL_STATE: #{INITIAL_STATE}"
puts "[09_symbol_literal] READY_STATE: #{READY_STATE}"
puts "[09_symbol_literal] QUOTED_SYMBOL: #{QUOTED_SYMBOL}"
puts "[09_symbol_literal] :streaming == :streaming: #{same_identity}"
puts "[09_symbol_literal] :booting == :streaming: #{different_identity}"
