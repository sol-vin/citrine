# ==============================================================================
# Basic 65 — `sizeof`, `instance_sizeof`, `alignof`, `offsetof`, & `uninitialized`
# Crystal 1.22 Book: Syntax and Semantics -> Low-level primitives -> Memory Layout
# ==============================================================================
# Crystal evaluates memory layout queries statically at compile time:
# - `sizeof(T)` / `alignof(T)` inspect stack representation size & byte alignment.
# - `instance_sizeof(Class)` inspects heap instance payload size.
# - `offsetof(T, @field)` returns exact byte offset of a field inside `T`.
# - `uninitialized T` reserves stack storage before explicit field initialization.

DEFAULT_VERTEX_U = 128
DEFAULT_VERTEX_V = 256

# === FEATURE: Static Memory Layout Primitives & `uninitialized` Storage ===
struct UvCoord
  property u : Int32
  property v : Int32

  def initialize(@u : Int32, @v : Int32)
  end
end

class HeapNode
  getter payload : Int32

  def initialize(@payload : Int32)
  end
end

raw_uv = uninitialized UvCoord
raw_uv = UvCoord.new(DEFAULT_VERTEX_U, DEFAULT_VERTEX_V)

puts "[65_sizeof_alignof_offsetof] sizeof(Int32)=#{sizeof(Int32)}, sizeof(UvCoord)=#{sizeof(UvCoord)}"
puts "[65_sizeof_alignof_offsetof] alignof(UvCoord)=#{alignof(UvCoord)}, offsetof(UvCoord, @v)=#{offsetof(UvCoord, @v)}"
puts "[65_sizeof_alignof_offsetof] instance_sizeof(HeapNode)=#{instance_sizeof(HeapNode)}"
puts "[65_sizeof_alignof_offsetof] Initialized raw_uv: u=#{raw_uv.u}, v=#{raw_uv.v}"
