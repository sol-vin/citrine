# ==============================================================================
# Basic 41 — Class Methods and Class Variables
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Class Variables
# ==============================================================================
# Class variables (`@@name`) store state shared across the entire class rather
# than per instance, typically accessed via class methods (`def self.method`).

FIRST_TICKET_ID = 1_000
ID_INCREMENT    =     1

# === FEATURE: Shared `@@class_variable` State & `def self.` Class Methods ===
class TextureHandlePool
  @@next_handle : Int32 = FIRST_TICKET_ID
  @@allocated_count : Int32 = 0

  def self.acquire : Int32
    handle = @@next_handle
    @@next_handle += ID_INCREMENT
    @@allocated_count += ID_INCREMENT
    handle
  end

  def self.allocated_count : Int32
    @@allocated_count
  end
end

h1 = TextureHandlePool.acquire
h2 = TextureHandlePool.acquire

puts "[41_class_methods_and_vars] Acquired handles: #{h1}, #{h2}"
puts "[41_class_methods_and_vars] Total allocated count: #{TextureHandlePool.allocated_count}"
