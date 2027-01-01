# ==============================================================================
# Basic 72 — Exhaustive `case ... in` & Implicit-Object `when .pred?`
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates compile-time exhaustive `case ... in` over enums and union types
# as well as implicit-receiver `when .method` predicate branches.

enum DmaChannel
  Vif0
  Vif1
  Gif
  FromSpr
  ToSpr
end

def channel_addr_hex(ch : DmaChannel) : String
  case ch
  in DmaChannel::Vif0    then "0x10008000"
  in DmaChannel::Vif1    then "0x10009000"
  in DmaChannel::Gif     then "0x1000A000"
  in DmaChannel::FromSpr then "0x1000D000"
  in DmaChannel::ToSpr   then "0x1000D400"
  end
end

def describe_atom(atom : Int32 | String | Bool) : String
  case atom
  in Int32  then "int(#{atom * 2})"
  in String then "str(#{atom.upcase})"
  in Bool   then atom ? "flag(ON)" : "flag(OFF)"
  end
end

def classify_temperature(celsius : Int32) : String
  case celsius
  when .<=(0) then "freezing"
  when .<(25) then "nominal"
  when .<(75) then "warm"
  else             "throttled"
  end
end

puts "[72_exhaustive_case_in_and_implicit_obj] gif=#{channel_addr_hex(DmaChannel::Gif)} spr=#{channel_addr_hex(DmaChannel::ToSpr)}"
puts "[72_exhaustive_case_in_and_implicit_obj] atoms=#{describe_atom(21)},#{describe_atom("iop")},#{describe_atom(true)}"
puts "[72_exhaustive_case_in_and_implicit_obj] temps=#{classify_temperature(-4)},#{classify_temperature(20)},#{classify_temperature(55)},#{classify_temperature(90)}"
