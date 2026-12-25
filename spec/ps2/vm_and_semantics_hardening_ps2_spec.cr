require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: VM, GC, Language Semantics & NFA Regex Hardening" do
  ps2_test("crystal_semantics_hardening", "verifies Int32? 0-vs-nil, catchable DivisionByZeroError, signed Int8/Int16 pointers, structural ==, multi-arg overloads, macros, and Thompson NFA regex on PS2 EE") do |tc|
    tc.source <<-'CR'
      module BonusTrait
        macro included
          def trait_bonus : Int32
            15
          end
        end
      end

      class UnitBase
        def step_cost : Int32
          2
        end

        # Implicit self call must dispatch virtually to subclass override!
        def total_move_cost(steps : Int32) : Int32
          steps * step_cost
        end

        macro inherited
          def unit_class_tag : String
            "{{@type.name}}"
          end
        end
      end

      class ScoutUnit < UnitBase
        include BonusTrait

        def step_cost : Int32
          5
        end
      end

      def score_pair(a : Int32, b : Int32) : Int32
        (a * 10) + b
      end

      def score_pair(a : Int32, b : String) : Int32
        (a * 100) + b.size
      end

      def score_pair(a : String, b : Int32) : Int32
        (a.size * 1000) + b
      end

      macro literal_loop_sum
        ({% for n in [4, 6, 10] %}{{n}} + {% end %}0) +
        ({% for t in {1, 2, 3} %}{{t}} + {% end %}0) +
        ({% for r in 1..4 %}{{r}} + {% end %}0)
      end

      # 1. Int32? zero vs nil disambiguation (Enumerable#index, Array#[]?, Hash#[]?)
      nums = [10, 20, 30]
      idx0 = nums.index(10)
      idx_miss = nums.index(999)
      Test.assert(!idx0.nil?, "index_0_not_nil")
      Test.assert(idx0 == 0, "index_0_equals_zero")
      Test.assert(idx_miss.nil?, "index_miss_is_nil")

      branch_zero_taken = false
      if found0 = nums.index(10)
        branch_zero_taken = (found0 == 0)
      end
      Test.assert(branch_zero_taken, "if_var_index_0_truthy")

      branch_miss_else = false
      if found_miss = nums.index(999)
        branch_miss_else = false
      else
        branch_miss_else = true
      end
      Test.assert(branch_miss_else, "if_var_index_miss_falsy")

      zero_arr = [0, 42]
      a_hit = zero_arr[0]?
      a_oob = zero_arr[9]?
      Test.assert(!a_hit.nil? && a_hit == 0, "array_idx_opt_zero_not_nil")
      Test.assert(a_oob.nil?, "array_idx_opt_oob_is_nil")

      scores = {"zero" => 0, "ten" => 10}
      h_hit = scores["zero"]?
      h_miss = scores["none"]?
      Test.assert(!h_hit.nil? && h_hit == 0, "hash_idx_opt_zero_not_nil")
      Test.assert(h_miss.nil?, "hash_idx_opt_miss_is_nil")

      # 2. Catchable runtime DivisionByZeroError (preserving locals across unwind)
      preserved_local = 73
      caught_div = 0
      begin
        denom = 0
        bad = 100 // denom
        caught_div = bad
      rescue ex : DivisionByZeroError
        caught_div = 901
      end
      Test.assert_equal(901, caught_div, "catch_div_by_zero")
      Test.assert_equal(73, preserved_local, "div_zero_preserves_locals")

      caught_mod = 0
      begin
        denom2 = 0
        bad2 = 55 % denom2
        caught_mod = bad2
      rescue ex : DivisionByZeroError
        caught_mod = 902
      end
      Test.assert_equal(902, caught_mod, "catch_mod_by_zero")

      # 3. Signed Pointer(Int8) and Pointer(Int16) sign-extending loads (lb / lh)
      p8 = Pointer(Int8).malloc(4)
      p8[0] = -5_i8
      p8[1] = -128_i8
      p8[2] = 127_i8
      Test.assert_equal(-5, p8[0].to_i, "ptr_int8_neg5")
      Test.assert_equal(-128, p8[1].to_i, "ptr_int8_min")
      Test.assert_equal(127, p8[2].to_i, "ptr_int8_max")

      p16 = Pointer(Int16).malloc(4)
      p16[0] = -300_i16
      p16[1] = -32768_i16
      p16[2] = 32000_i16
      Test.assert_equal(-300, p16[0].to_i, "ptr_int16_neg300")
      Test.assert_equal(-32768, p16[1].to_i, "ptr_int16_min")
      Test.assert_equal(32000, p16[2].to_i, "ptr_int16_pos")

      # 4. Structural == and != across distinct Array, Tuple, Hash, and NamedTuple instances
      arr1 = [1, 2, 3]
      arr2 = [1, 2, 3]
      arr3 = [1, 2, 9]
      Test.assert(arr1 == arr2, "structural_array_eq")
      Test.assert(arr1 != arr3, "structural_array_ne")

      tup1 = {10, "ee", 30}
      tup2 = {10, "ee", 30}
      tup3 = {10, "gs", 30}
      Test.assert(tup1 == tup2, "structural_tuple_eq")
      Test.assert(tup1 != tup3, "structural_tuple_ne")

      map1 = {"x" => 11, "y" => 22}
      map2 = {"y" => 22, "x" => 11}
      map3 = {"x" => 11, "y" => 99}
      Test.assert(map1 == map2, "structural_hash_eq_order_independent")
      Test.assert(map1 != map3, "structural_hash_ne")

      nt1 = {hp: 250, mp: 80}
      nt2 = {hp: 250, mp: 80}
      Test.assert(nt1 == nt2, "structural_named_tuple_eq")

      # 5. Multi-parameter overloads, implicit-self virtual dispatch & macro hooks
      Test.assert_equal(34, score_pair(3, 4), "overload_int_int")
      Test.assert_equal(305, score_pair(3, "hello"), "overload_int_str")
      Test.assert_equal(3009, score_pair("ps2", 9), "overload_str_int")

      scout = ScoutUnit.new
      Test.assert_equal(20, scout.total_move_cost(4), "implicit_self_virtual_dispatch")
      Test.assert_equal(15, scout.trait_bonus, "macro_included_hook")
      Test.assert_equal("ScoutUnit", scout.unit_class_tag, "macro_inherited_hook")
      Test.assert_equal(36, literal_loop_sum, "macro_for_array_tuple_range")

      # 6. Linear-time Thompson NFA regex (grouping, alternation, pathological backtracking resistance)
      aaa = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      nfa_pos = aaa =~ /(a?){15}a{15}/
      Test.assert(!nfa_pos.nil? && nfa_pos == 0, "thompson_nfa_linear_match")

      hw_tag = "ps2_ee_294mhz"
      tag_pos = hw_tag =~ /^(ps1|ps2)_[a-z]+_\d+mhz$/
      Test.assert(!tag_pos.nil? && tag_pos == 0, "thompson_nfa_group_alt_anchors")
      bad_pos = hw_tag =~ /^(ps3|psp)_[a-z]+$/
      Test.assert(bad_pos.nil?, "thompson_nfa_non_match_nil")
    CR
    tc.run_and_verify(timeout: 12.seconds)
  end

  ps2_test("vm_memory_gc_and_fibers_hardening", "verifies sub-Slice GC retention, Hash rehash under auto-GC, ContextClear + GC.collect, and contended Fiber/Channel register preservation") do |tc|
    tc.source <<-'CR'
      # 1. Sub-Slice base_alloc_ptr retention across forced GC + fresh allocations
      def make_sub_slice : Bytes
        backing = Bytes.new(64) { |i| (i + 10).to_u8 }
        backing[16, 16]
      end

      sub = make_sub_slice
      GC.collect
      # Allocate noise buffers to overwrite any prematurely reclaimed heap block
      noise_sum = 0
      16.times do |k|
        tmp = Bytes.new(64, 0xEE_u8)
        noise_sum += tmp[0].to_i + k
      end
      GC.collect
      Test.assert_equal(26, sub[0].to_i, "sub_slice_retained_byte_0")
      Test.assert_equal(41, sub[15].to_i, "sub_slice_retained_byte_15")
      Test.assert(noise_sum > 0, "noise_allocated")

      # 2. Hash growth & rehash under active GC pressure
      table = {} of Int32 => String
      i = 0
      while i < 40
        table[i] = "val_#{i * 3}"
        i += 1
      end
      GC.collect
      Test.assert_equal(40, table.size, "hash_rehash_size_40")
      Test.assert_equal("val_0", table[0], "hash_rehash_entry_0")
      Test.assert_equal("val_69", table[23], "hash_rehash_entry_23")
      Test.assert_equal("val_117", table[39], "hash_rehash_entry_39")

      # 3. Context arena (ContextSet / ContextClear) interleaved with GC.collect
      persistent = ["survivor_alpha", "survivor_beta"]
      Citrine.make_vm_context(:transient_menu) do
        temp_items = [] of String
        12.times do |m|
          temp_items << "menu_entry_#{m}"
        end
        GC.collect
        Test.assert_equal(12, temp_items.size, "context_inner_live")
      end
      GC.collect
      Test.assert_equal("survivor_alpha", persistent[0], "pre_context_survivor_0")
      Test.assert_equal("survivor_beta", persistent[1], "pre_context_survivor_1")

      # 4. Contended bounded Channel + multiple cooperative Fibers preserving locals
      ch = Channel(Int32).new(2)
      spawn do
        local_bias = 100
        j = 1
        while j <= 5
          ch.send(local_bias + j)
          Fiber.yield
          j += 1
        end
      end

      spawn do
        local_bias2 = 200
        k = 1
        while k <= 5
          ch.send(local_bias2 + k)
          Fiber.yield
          k += 1
        end
      end

      total_recv = 0
      received_count = 0
      while received_count < 10
        total_recv += ch.receive
        received_count += 1
      end
      # (101+102+103+104+105) + (201+202+203+204+205) = 515 + 1015 = 1530
      Test.assert_equal(1530, total_recv, "contended_channel_fibers_sum")
    CR
    tc.run_and_verify(timeout: 12.seconds)
  end
end
