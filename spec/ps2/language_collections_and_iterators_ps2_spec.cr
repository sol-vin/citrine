require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Collections, Hygienic Iterators & Stdlib Parity" do
  it "executes Hash(K, V) collisions, rehash, tombstones, iteration, and GC root retention on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_hash_runtime_and_gc")
    tc.source(<<-'CR'
      class LootItem
        property power : Int32
        def initialize(@power : Int32)
        end
      end

      stats = {"hp" => 120, "mp" => 45}
      stats["atk"] = 33
      stats["hp"] = 150

      ok_basic = stats.size == 3 &&
                 stats["hp"] == 150 &&
                 stats["mp"] == 45 &&
                 stats["atk"] == 33 &&
                 stats.has_key?("mp") &&
                 !stats.has_key?("def") &&
                 stats["def"].nil? &&
                 stats.fetch("def", 99) == 99 &&
                 stats.fetch("atk", 99) == 33

      # Stress dynamic String keys across multiple 2x load-factor rehashes + tombstone deletes
      dyn = {} of String => Int32
      40.times do |i|
        dyn["slot_#{i}"] = i * 10
      end
      deleted_10 = dyn.delete("slot_10")
      deleted_25 = dyn.delete("slot_25")
      missing_del = dyn.delete("nope")
      # Re-insert over tombstones and add new keys
      dyn["slot_25"] = 999
      dyn["extra_a"] = 111

      sum_vals = 0
      key_cnt = 0
      dyn.each do |k, v|
        if k.starts_with?("slot_") || k == "extra_a"
          key_cnt += 1
          sum_vals += v
        end
      end

      # Sum of 0..39 * 10 = 7800; minus 100 (slot_10) minus 250 (slot_25) + 999 + 111 = 8560; count = 40
      ok_rehash = deleted_10 == 100 &&
                  deleted_25 == 250 &&
                  missing_del.nil? &&
                  dyn.size == 40 &&
                  key_cnt == 40 &&
                  sum_vals == 8560 &&
                  dyn.keys.size == 40 &&
                  dyn.values.size == 40

      # Verify GC traces heap objects stored solely as Hash values
      vault = Hash(Int32, LootItem).new
      vault[7] = LootItem.new(777)
      vault[9] = LootItem.new(999)
      200.times do |i|
        _trash = LootItem.new(i)
      end
      GC.collect
      ok_gc = vault[7].power == 777 && vault[9].power == 999

      dyn.clear
      ok_clear = dyn.empty? && dyn.size == 0

      if ok_basic && ok_rehash && ok_gc && ok_clear
        debug_puts "[CITRINE TEST] Hash Runtime, Rehash, Tombstones & GC: PASS"
      else
        debug_puts "[CITRINE TEST] Hash FAIL basic=#{ok_basic} rehash=#{ok_rehash}(cnt=#{key_cnt},sum=#{sum_vals},sz=#{dyn.size}) gc=#{ok_gc} clr=#{ok_clear}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] Hash Runtime, Rehash, Tombstones & GC: PASS")
  end

  it "executes NamedTuple, MultiAssign destructuring, Bytes/Slice, and module @@class_vars on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_namedtuple_slice_multiassign")
    tc.source(<<-'CR'
      module WorldClock
        @@ticks = 5
        def self.bump(delta : Int32)
          @@ticks += delta
        end
        def self.ticks
          @@ticks
        end
      end

      def make_hud_cfg
        {x: 32, y: 64, title: "CITRINE"}
      end

      WorldClock.bump(7)
      cfg = make_hud_cfg
      ok_nt = WorldClock.ticks == 12 &&
              cfg[:x] == 32 &&
              cfg["y"] == 64 &&
              cfg[:title] == "CITRINE" &&
              cfg[:missing]?.nil? &&
              cfg.size == 3

      a, b = 14, 29
      a, b = b, a
      tx, ty, label = {100, 200, "SWAP_OK"}
      ok_multi = a == 29 && b == 14 && tx == 100 && ty == 200 && label == "SWAP_OK"

      pairs = [{1, 10}, {2, 20}, {3, 30}]
      pair_acc = 0
      pairs.each do |(lhs, rhs)|
        pair_acc += lhs * rhs
      end
      # 10 + 40 + 90 = 140
      ok_unpack = pair_acc == 140

      buf = Bytes.new(8) { |i| (i * 5 + 1).to_u8 }
      buf[3] = 200_u8
      ptr = buf.to_unsafe
      slice_sum = 0
      buf.each do |byte_val|
        slice_sum += byte_val
      end
      # Initial: 1, 6, 11, 16, 21, 26, 31, 36 (sum 148); buf[3]=200 (+184) => 332
      ok_slice = buf.size == 8 && !buf.empty? && ptr[3] == 200 && slice_sum == 332

      if ok_nt && ok_multi && ok_unpack && ok_slice
        debug_puts "[CITRINE TEST] NamedTuple, MultiAssign, Unpack & Slice: PASS"
      else
        debug_puts "[CITRINE TEST] NT/Slice FAIL nt=#{ok_nt} multi=#{ok_multi} unpack=#{ok_unpack} slice=#{ok_slice}(sum=#{slice_sum})"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] NamedTuple, MultiAssign, Unpack & Slice: PASS")
  end

  it "executes hygienic yield inlining, early return scoping, break values, and next values on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_hygienic_iterators_and_control_flow")
    tc.source(<<-'CR'
      class Bag
        def initialize(@items : Array(Int32))
        end

        def each
          i = 0
          while i < @items.size
            yield @items[i]
            i += 1
          end
          999
        end
      end

      def fold_range(limit : Int32, guard : Bool)
        return -77 unless guard
        i = 1
        acc = 0
        while i <= limit
          acc += yield(i)
          i += 1
        end
        acc
      end

      def caller_early_return(bag : Bag) : Int32
        bag.each do |v|
          return v * 100 if v == 30
        end
        -1
      end

      # 1. Local variable hygiene: caller `i` and `acc` must NOT be clobbered by fold_range's `i` and `acc`!
      i = 555
      acc = 888
      folded_skip = fold_range(4, false) { |x| x * 10 }
      folded_ok = fold_range(4, true) do |x|
        next 100 if x == 3
        x * 10
      end
      # x=1 -> 10, x=2 -> 20, x=3 -> 100 (via `next 100`), x=4 -> 40 => 170
      ok_hygiene = (i == 555 && acc == 888 && folded_skip == -77 && folded_ok == 170)

      # 2. `break val` across while, loop, times, Range#each, Array#each, and custom yielding Bag#each
      k = 0
      w_val = while k < 10
        k += 1
        break 42 if k == 4
      end

      l_cnt = 0
      l_val = loop do
        l_cnt += 1
        next if l_cnt < 3
        break l_cnt * 11
      end

      t_val = 10.times do |idx|
        break 73 if idx == 5
      end

      r_val = (1..10).each do |rv|
        break rv * 2 if rv == 6
      end

      bag = Bag.new([10, 20, 30, 40])
      bag_brk = bag.each do |bv|
        break bv + 7 if bv == 20
      end
      bag_ret = caller_early_return(bag)

      # 3. `next val` inside Array#map
      mapped = [1, 2, 3, 4].map do |n|
        next n * 100 if n.even?
        n + 1
      end
      # [2, 200, 4, 400]
      ok_map = mapped[0] == 2 && mapped[1] == 200 && mapped[2] == 4 && mapped[3] == 400

      ok_breaks = w_val == 42 && l_val == 33 && t_val == 73 && r_val == 12 && bag_brk == 27 && bag_ret == 3000

      if ok_hygiene && ok_breaks && ok_map
        debug_puts "[CITRINE TEST] Hygienic Inliner, Break/Next Values & Return: PASS"
      else
        debug_puts "[CITRINE TEST] Hygiene/Ctrl FAIL hyg=#{ok_hygiene}(i=#{i},acc=#{acc},sk=#{folded_skip},ok=#{folded_ok}) brk=#{ok_breaks}(w=#{w_val},l=#{l_val},t=#{t_val},r=#{r_val},b=#{bag_brk},ret=#{bag_ret}) map=#{ok_map}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] Hygienic Inliner, Break/Next Values & Return: PASS")
  end

  it "executes Enumerable, Range, String, Char, Operators, and Math stdlib on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_enumerable_string_math_stdlib")
    tc.source(<<-'CR'
      class Tag
        def initialize(@label : String)
        end
        def to_s : String
          "<#{@label}>"
        end
      end

      # 1. Range first-class methods
      r_inc = 2..6
      r_exc = 2...6
      ok_range = r_inc.begin == 2 && r_inc.end == 6 && !r_inc.excludes_end? && r_exc.excludes_end? &&
                 r_inc.size == 5 && r_exc.size == 4 &&
                 r_inc.includes?(6) && !r_exc.includes?(6) && (r_inc === 4) &&
                 r_inc.sum == 20 && r_exc.to_a.size == 4

      # 2. Enumerable & Array methods
      nums = [5, 1, 4, 2, 3]
      nums.sort!
      ok_sort = nums[0] == 1 && nums[4] == 5

      words = ["pear", "apple", "mango"]
      words.sort!
      ok_str_sort = words[0] == "apple" && words[1] == "mango" && words[2] == "pear"

      desc = [3, 9, 1, 7]
      desc.sort! { |a, b| b <=> a }
      desc.reverse!
      # sort desc -> [9, 7, 3, 1]; reverse! -> [1, 3, 7, 9]
      ok_custom_sort = desc[0] == 1 && desc[1] == 3 && desc[2] == 7 && desc[3] == 9

      ewi_sum = 0
      [10, 20, 30].each_with_index do |val, idx|
        ewi_sum += val * (idx + 1)
      end
      # 10*1 + 20*2 + 30*3 = 140

      odds = [1, 2, 3, 4, 5].reject { |x| x.even? }
      mixed = [nil, 10, nil, 25].compact
      del_arr = [10, 20, 30, 20, 40]
      del_at = del_arr.delete_at(0) # 10 -> [20, 30, 20, 40]
      del_v = del_arr.delete(20)     # 20 -> [30, 40]

      ok_enum = ok_sort && ok_str_sort && ok_custom_sort &&
                ewi_sum == 140 &&
                odds.size == 3 && odds.sum == 9 &&
                mixed.size == 2 && mixed.sum == 35 &&
                del_at == 10 && del_v == 20 && del_arr.join("-") == "30-40" &&
                nums.any? { |x| x == 4 } &&
                nums.all? { |x| x.positive? } &&
                nums.none? { |x| x.negative? } &&
                nums.find { |x| x > 3 } == 4 &&
                nums.index(3) == 2 && nums.index(99).nil? && nums.index(1) == 0 && !nums.index(1).nil? &&
                nums.includes?(5) && !nums.includes?(9) &&
                nums.count { |x| x.odd? } == 3 &&
                nums.min == 1 && nums.max == 5

      # 3. String, Char, Operators & Math
      raw = "hello_ps2\r\n"
      clean = raw.chomp
      sub1 = clean[0, 5]
      sub2 = clean[6..-1]
      rep = "ab_cd_ab".replace("ab", "XY")
      ch = clean[0]
      tag_s = "tag=#{Tag.new("EE")}"
      parsed_i = "-456".to_i
      parsed_f = "-2.5".to_f

      ok_str = clean == "hello_ps2" && clean.bytesize == 9 &&
               sub1 == "hello" && sub2 == "ps2" &&
               rep == "XY_cd_XY" &&
               ch == 'h' && ch.ord == 104 && 65.chr.to_s == "A" &&
               '7'.ascii_number? && !'7'.ascii_letter? && 'z'.ascii_letter? && ' '.ascii_whitespace? &&
               tag_s == "tag=<EE>" &&
               parsed_i == -456 && parsed_f == -2.5_f32

      hypot_v = Math.hypot(3.0_f32, 4.0_f32)
      tan_z = Math.tan(0.0_f32)
      atan_v = Math.atan2(1.0_f32, 1.0_f32) # ~0.7854
      ok_math = (2 ** 10 == 1024) && (2.0_f32 ** 3 == 8.0_f32) &&
                ((10 <=> 20) == -1) && (("b" <=> "a") == 1) &&
                4.even? && 5.odd? && 0.zero? && (-3).negative? &&
                hypot_v > 4.99_f32 && hypot_v < 5.01_f32 &&
                tan_z > -0.01_f32 && tan_z < 0.01_f32 &&
                atan_v > 0.77_f32 && atan_v < 0.80_f32 &&
                Math.min(12, 7) == 7 && Math.max(12, 7) == 12

      if ok_range && ok_enum && ok_str && ok_math
        debug_puts "[CITRINE TEST] Enumerable, Range, String, Char & Math Stdlib: PASS"
      else
        debug_puts "[CITRINE TEST] Stdlib FAIL rng=#{ok_range} enum=#{ok_enum} str=#{ok_str}(c=#{clean},s1=#{sub1},s2=#{sub2},r=#{rep},t=#{tag_s},pi=#{parsed_i}) math=#{ok_math}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] Enumerable, Range, String, Char & Math Stdlib: PASS")
  end
end
