# ==============================================================================
# Basic 71 — Short Block Syntax (`&.method`) & Method Proc Pointers (`->fn`)
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates concise `&.method` / `&.op(arg)` block shorthand alongside
# first-class function and bound-method `Proc` pointers (`->fn(Type)`).

class SignalScaler
  def initialize(@factor : Int32, @bias : Int32)
  end

  def apply(sample : Int32) : Int32
    sample * @factor + @bias
  end
end

def triple_plus_one(n : Int32) : Int32
  n * 3 + 1
end

def run_pipeline(values : Array(Int32), stage : Int32 -> Int32) : Array(Int32)
  values.map { |v| stage.call(v) }
end

words = ["  ee ", " gs  ", " vu0 ", " spu2 "]
cleaned = words.map(&.strip).map(&.upcase)

raw_samples = [1, 2, 3, 4, 5, 6]
boosted_evens = raw_samples.select(&.even?).map(&.*(10)).map(&.+(5))

free_proc = ->triple_plus_one(Int32)
scaler = SignalScaler.new(4, -2)
bound_proc = ->scaler.apply(Int32)

stage_a = run_pipeline([2, 5, 8], free_proc)
stage_b = run_pipeline(stage_a, bound_proc)

puts "[71_short_block_and_proc_pointers] cleaned=#{cleaned.join(",")}"
puts "[71_short_block_and_proc_pointers] boosted_evens=#{boosted_evens.map(&.to_s).join(",")}"
puts "[71_short_block_and_proc_pointers] arity=#{free_proc.arity} stage_a=#{stage_a.map(&.to_s).join(",")} stage_b=#{stage_b.map(&.to_s).join(",")}"
