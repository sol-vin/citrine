# Seed-driven `COV1` code overlay (`OVL/CIPHER.OVL`) using `overlay do ... end`.
# Local state variables (`rounds`, `rolling_hash`) are hoisted automatically into
# `.ovl_bss` (`0x003C0000`) and wiped to zero on `Overlay.unload`.

overlay do
  rounds = 0
  rolling_hash = 0

  def mix_step(cur : Int32, step_no : Int32) : Int32
    ((cur * 33) ^ (step_no * 97)) & 0x7FFF
  end

  init do |seed|
    rounds = 0
    rolling_hash = (seed.to_i32 & 0xFFFF) + 7
    puts "[78_overlay:cipher] init seed=#{seed} start_hash=#{rolling_hash}"
  end

  step do
    rounds += 1
    rolling_hash = mix_step(rolling_hash, rounds)
  end

  draw do
    puts "[78_overlay:cipher] report rounds=#{rounds} hash=#{rolling_hash}"
  end

  shutdown do
    puts "[78_overlay:cipher] shutdown after #{rounds} steps"
  end
end
