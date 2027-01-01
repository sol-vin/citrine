# ==============================================================================
# Basic 69 — Generic Factories, Numeric Type Args, Variadic `*T` & `forall`
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates:
#   1. Static factory methods on generics (`Result(T, E).ok(...)` / `.err(...)`),
#      reopening a generic type, and generic `alias` (`ScoreResult`).
#   2. Compile-time integer generic arguments (`FixedRing(T, N)`).
#   3. Variadic splat generic parameters (`PacketTuple(Tag, *T)`).
#   4. Free-variable `forall` generic methods (`def zip_pair(a : A, b : B) forall A, B`).

struct Result(T, E)
  getter? ok : Bool

  def initialize(@ok : Bool, @val : T?, @err : E?)
  end

  def self.ok(value : T) : Result(T, E)
    Result(T, E).new(true, value, nil)
  end

  def self.err(error : E) : Result(T, E)
    Result(T, E).new(false, nil, error)
  end

  def unwrap_or(fallback : T) : T
    if @ok
      if v = @val
        return v
      end
    end
    fallback
  end

  def error_text : String
    if e = @err
      e.to_s
    else
      "none"
    end
  end
end

# Reopen `Result(T, E)` to add formatting helper
struct Result(T, E)
  def status_badge : String
    @ok ? "OK" : "ERR(#{error_text})"
  end
end

alias ScoreResult = Result(Int32, String)

# Numeric compile-time generic argument `N`
class FixedRing(T, N)
  getter size : Int32

  def initialize
    @buf = [] of T
    @size = 0
  end

  def capacity : Int32
    N
  end

  def push(item : T) : Nil
    if @buf.size < N
      @buf << item
    else
      # Shift ring window left by 1 slot and overwrite tail
      i = 0
      while i + 1 < N
        @buf[i] = @buf[i + 1]
        i += 1
      end
      @buf[N - 1] = item
    end
    @size = @buf.size
  end

  def to_csv : String
    @buf.map(&.to_s).join(",")
  end
end

# Variadic `*T` generic type argument list
struct PacketTuple(Tag, *T)
  getter tag : Tag
  getter fields : Tuple(*T)

  def initialize(@tag : Tag, *elems : *T)
    @fields = elems
  end

  def arity : Int32
    @fields.size
  end
end

struct PairBox(A, B)
  getter left : A
  getter right : B

  def initialize(@left : A, @right : B)
  end
end

def zip_pair(a : A, b : B) : PairBox(A, B) forall A, B
  PairBox(A, B).new(a, b)
end

r_ok = ScoreResult.ok(9001)
r_err = Result(Int32, String).err("timeout")

ring = FixedRing(Int32, 4).new
[10, 20, 30, 40, 50, 60].each { |v| ring.push(v) }

pkt = PacketTuple(String, Int32, String, Bool).new("TELEMETRY", 294, "MHz", true)
zipped = zip_pair("EE_CORE", 128)

puts "[69_generic_factories_numeric_and_variadic] result_ok=#{r_ok.status_badge}:#{r_ok.unwrap_or(0)} result_err=#{r_err.status_badge}:#{r_err.unwrap_or(-1)}"
puts "[69_generic_factories_numeric_and_variadic] ring_cap=#{ring.capacity} ring_size=#{ring.size} ring_window=#{ring.to_csv}"
puts "[69_generic_factories_numeric_and_variadic] packet=#{pkt.tag} arity=#{pkt.arity} f0=#{pkt.fields[0]} f1=#{pkt.fields[1]}"
puts "[69_generic_factories_numeric_and_variadic] forall_zip=#{zipped.left}:#{zipped.right}"
