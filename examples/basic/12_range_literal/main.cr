# ==============================================================================
# Basic 12 — Range Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Range
# ==============================================================================
# `Range` literals represent an interval between a start and end bound:
# - Two dots (`a..b`) include the end bound `b`.
# - Three dots (`a...b`) exclude the end bound `b`.

FIRST_VOICE_CHANNEL =  0
VOICE_CHANNEL_COUNT = 24
LAST_VOICE_CHANNEL  = 23

# === FEATURE: Inclusive (`..`) vs. Exclusive (`...`) Range Literals ===
inclusive_channels = FIRST_VOICE_CHANNEL..LAST_VOICE_CHANNEL
exclusive_channels = FIRST_VOICE_CHANNEL...VOICE_CHANNEL_COUNT

puts "[12_range_literal] Inclusive (0..23) includes 23?: #{inclusive_channels.includes?(LAST_VOICE_CHANNEL)}"
puts "[12_range_literal] Inclusive (0..23) includes 24?: #{inclusive_channels.includes?(VOICE_CHANNEL_COUNT)}"
puts "[12_range_literal] Exclusive (0...24) includes 23?: #{exclusive_channels.includes?(LAST_VOICE_CHANNEL)}"
puts "[12_range_literal] Exclusive (0...24) includes 24?: #{exclusive_channels.includes?(VOICE_CHANNEL_COUNT)}"
