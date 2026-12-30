# ==============================================================================
# Basic 36 — Type Restrictions and Return Types
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Type Restrictions / Return Types
# ==============================================================================
# Parameter restrictions (`param : Type`) and explicit return-type contracts
# (`def name(...) : ReturnType`) enforce exact API boundaries at compile time.

VRAM_PAGE_BLOCKS = 32
ALLOCATED_PAGES  =  6

# === FEATURE: Explicit Parameter Type Restrictions & `: ReturnType` ===
def pages_to_vram_blocks(page_count : Int32, blocks_per_page : Int32) : Int32
  page_count * blocks_per_page
end

used_blocks = pages_to_vram_blocks(ALLOCATED_PAGES, VRAM_PAGE_BLOCKS)
puts "[36_type_restrictions_and_return] #{ALLOCATED_PAGES} pages => #{used_blocks} GS VRAM blocks"
