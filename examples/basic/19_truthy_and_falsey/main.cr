# ==============================================================================
# Basic 19 — Truthy and Falsey Values
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> Truthy and Falsey Values
# ==============================================================================
# In Crystal, ONLY `false` and `nil` are falsey. Every other value—including
# integer `0` and an empty string `""`—is truthy!

ZERO_INTEGER = 0
EMPTY_TEXT   = ""

# === FEATURE: Strict Truthiness Rule (`false` and `nil` vs. `0` and `""`) ===
false_is_truthy = false ? true : false
nil_is_truthy = nil ? true : false
zero_is_truthy = ZERO_INTEGER ? true : false
empty_is_truthy = EMPTY_TEXT ? true : false

puts "[19_truthy_and_falsey] false is truthy?: #{false_is_truthy}"
puts "[19_truthy_and_falsey] nil is truthy?: #{nil_is_truthy}"
puts "[19_truthy_and_falsey] 0 is truthy?: #{zero_is_truthy}"
puts "[19_truthy_and_falsey] \"\" is truthy?: #{empty_is_truthy}"
