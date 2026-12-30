# ==============================================================================
# Basic 13 — Regex Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Regex
# ==============================================================================
# Regular expression literals are enclosed in slashes `/.../` and match text
# patterns via `.matches?` (boolean test) or `=~` (byte offset of first match).

SAMPLE_BOOT_LINE = "BOOT2 = cdrom0:\\SLUS_209.00;1"
SAMPLE_INVALID   = "BOOT2 = host0:invalid"

# === FEATURE: `/pattern/` Regex Literal, `.matches?`, and `=~` Offset ===
disc_id_pattern = /SLUS_[0-9]+/

matches_valid = disc_id_pattern.matches?(SAMPLE_BOOT_LINE)
matches_invalid = disc_id_pattern.matches?(SAMPLE_INVALID)
first_match_index = (SAMPLE_BOOT_LINE =~ disc_id_pattern)

puts "[13_regex_literal] Valid boot line matches?: #{matches_valid}"
puts "[13_regex_literal] Invalid boot line matches?: #{matches_invalid}"
puts "[13_regex_literal] Match byte offset (=~): #{first_match_index.inspect}"
