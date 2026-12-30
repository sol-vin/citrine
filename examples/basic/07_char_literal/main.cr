# ==============================================================================
# Basic 07 — Char Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Char
# ==============================================================================
# A `Char` literal is enclosed in single quotes `'...'` and represents a single
# 21-bit Unicode codepoint (not merely a 1-byte ASCII value).

# === FEATURE: ASCII & Unicode `\u{...}` Character Literals ===
GRADE_RANK_S = 'S'
OMEGA_GLYPH  = '\u{03A9}' # Greek Capital Letter Omega (U+03A9)
STAR_GLYPH   = '\u{2605}' # Black Star (U+2605)

puts "[07_char_literal] GRADE_RANK_S: '#{GRADE_RANK_S}' (codepoint=#{GRADE_RANK_S.ord})"
puts "[07_char_literal] OMEGA_GLYPH: '#{OMEGA_GLYPH}' (codepoint=#{OMEGA_GLYPH.ord})"
puts "[07_char_literal] STAR_GLYPH: '#{STAR_GLYPH}' (codepoint=#{STAR_GLYPH.ord})"
