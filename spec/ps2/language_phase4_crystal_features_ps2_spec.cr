require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware Execution: Phase 4 Crystal Language & Stdlib Features" do
  ps2_test("phase4_crystal_features", "executes select/when, **opts, Set, Deque, BitArray, typeof, offsetof, alignof, __LINE__, and {% verbatim %} on PS2 EE") do |tc|
    tc.source <<-CR
      struct SensorFrame
        property id : Int32
        property sample : Float32
        property flags : Int32

        def initialize(@id : Int32, @sample : Float32, @flags : Int32)
        end
      end

      def compute_layout(width : Int32 = 10, height : Int32 = 20, pad : Int32 = 2) : Int32
        (width + pad) * (height + pad)
      end

      macro emit_raw_tag
        {% verbatim do %}
          "RAW_{{UNEXPANDED}}_TAG"
        {% end %}
      end

      # 1. Double-splat **opts
      cfg = {height: 18, width: 28, pad: 2}
      Test.assert_equal(600, compute_layout(**cfg), "double_splat_named_tuple")
      partial_cfg = {width: 18}
      Test.assert_equal(440, compute_layout(**partial_cfg), "double_splat_with_defaults")

      # 2. Set(T) & custom collection literal Set{...}
      s1 = Set{10, 20, 10, 30}
      s2 = Set{20, 40}
      Test.assert_equal(3, s1.size, "set_dedup_size")
      Test.assert(s1.includes?(20), "set_includes_20")
      Test.assert(!s1.includes?(99), "set_not_includes_99")
      su = s1 | s2
      si = s1 & s2
      sd = s1 - s2
      Test.assert_equal(4, su.size, "set_union_size")
      Test.assert_equal(1, si.size, "set_intersection_size")
      Test.assert(si.includes?(20), "set_intersection_elem")
      Test.assert_equal(2, sd.size, "set_diff_size")

      # 3. Deque(T) double-ended ring buffer
      dq = Deque(Int32).new
      dq.push_back(20)
      dq.push_front(10)
      dq.push_back(30)
      dq.push_front(5)
      Test.assert_equal(4, dq.size, "deque_size")
      Test.assert_equal(5, dq[0], "deque_idx_0")
      Test.assert_equal(30, dq[3], "deque_idx_3")
      Test.assert_equal(5, dq.pop_front, "deque_pop_front")
      Test.assert_equal(30, dq.pop_back, "deque_pop_back")
      Test.assert_equal(2, dq.size, "deque_after_pops")

      # 4. BitArray packed 32-bit word bitset
      bits = BitArray.new(100)
      bits[0] = true
      bits[31] = true
      bits[32] = true
      bits[99] = true
      bits.toggle(31)
      Test.assert(bits[0], "bit_0_true")
      Test.assert(!bits[31], "bit_31_toggled_false")
      Test.assert(bits[32], "bit_32_true")
      Test.assert(bits[99], "bit_99_true")
      Test.assert_equal(3, bits.count(true), "bitarray_count_true")

      # 5. Multi-channel CSP select / when + else + spawned fiber wakeup
      ch_a = Channel(Int32).new(2)
      ch_b = Channel(Int32).new(2)

      non_blocking = 0
      select
      when x = ch_a.receive
        non_blocking = x
      when y = ch_b.receive
        non_blocking = y
      else
        non_blocking = 777
      end
      Test.assert_equal(777, non_blocking, "select_else_nonblocking")

      ch_b.send(4242)
      ready_pick = 0
      select
      when x = ch_a.receive
        ready_pick = x + 1
      when y = ch_b.receive
        ready_pick = y
      end
      Test.assert_equal(4242, ready_pick, "select_ready_channel_b")

      spawn do
        Fiber.yield
        ch_a.send(9191)
      end
      fiber_pick = 0
      select
      when x = ch_a.receive
        fiber_pick = x
      when y = ch_b.receive
        fiber_pick = y
      end
      Test.assert_equal(9191, fiber_pick, "select_blocking_fiber_wakeup")

      # 6. Compile-time reflection & macro verbatim
      Test.assert_equal(0, offsetof(SensorFrame, @id), "offsetof_field_0")
      Test.assert_equal(4, offsetof(SensorFrame, @sample), "offsetof_field_1")
      Test.assert_equal(8, offsetof(SensorFrame, @flags), "offsetof_field_2")
      Test.assert_equal(4, alignof(SensorFrame), "alignof_struct")
      Test.assert(typeof(ready_pick) == typeof(123), "typeof_int_eq")
      Test.assert(typeof(ready_pick) != typeof("abc"), "typeof_int_ne_str")
      Test.assert(__LINE__ > 90, "magic_line_positive")
      Test.assert_equal("RAW_{{UNEXPANDED}}_TAG", emit_raw_tag, "macro_verbatim_preserved")
    CR
    tc.run_and_verify(timeout: 12.seconds)
  end
end
