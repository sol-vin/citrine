# ==============================================================================
# Basic 02 — Comments and Documenting Code
# Crystal 1.22 Book: Syntax and Semantics -> Comments / Documenting Code
# ==============================================================================
# Crystal uses `#` for all comments (there are no multi-line `/* ... */` blocks).
# Leading `#` lines placed directly above a constant, type, or method serve as
# official documentation extracted by `crystal docs` and Citrine's Docs Viewer.

# === FEATURE: Documentation Comments Above Declarations ===

# Horizontal resolution (in pixels) of a progressive PS2 EDTV framebuffer.
EDTV_WIDTH_PX = 640

# Vertical resolution (in pixels) of a standard PS2 NTSC framebuffer.
NTSC_HEIGHT_PX = 448

# === FEATURE: Single-Line & Trailing Inline Comments ===
# Compute total framebuffer pixel count while inline `#` notes explain intent.
total_pixels = EDTV_WIDTH_PX * NTSC_HEIGHT_PX # Ignored completely by the compiler

puts "[02_comments_and_docs] Framebuffer dimensions: #{EDTV_WIDTH_PX}x#{NTSC_HEIGHT_PX}"
puts "[02_comments_and_docs] Documented pixel count: #{total_pixels}"
