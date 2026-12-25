require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "PS2 Hardware SPRAM Exceptions, First-Class Procs, Generics & Idiomatic OOP" do
  it "executes nested begin/rescue/else/ensure, cross-call unwinding, early return ensure, and Fiber isolation on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_spram_exceptions_and_ensure")
    tc.source(<<-'CR'
      class NetError < Exception
        getter code : Int32
        def initialize(@message : String, @code : Int32)
        end
      end

      class TimeoutError < NetError
      end

      class ValidationError < Exception
      end

      module TraceLog
        @@events = ""
        def self.push(tag : String)
          if @@events.empty?
            @@events = tag
          else
            @@events = "#{@@events},#{tag}"
          end
        end
        def self.events : String
          @@events
        end
        def self.reset
          @@events = ""
        end
      end

      def leaf_boom(should_fail : Bool) : Int32
        if should_fail
          raise TimeoutError.new("gateway_timeout", 504)
        end
        200
      end

      def middle_frame(should_fail : Bool) : Int32
        begin
          TraceLog.push("mid_begin")
          leaf_boom(should_fail)
        rescue ex : ValidationError
          TraceLog.push("mid_wrong_rescue")
          -1
        ensure
          TraceLog.push("mid_ensure")
        end
      end

      def early_return_with_ensure : Int32
        begin
          TraceLog.push("ret_begin")
          return 77
        ensure
          TraceLog.push("ret_ensure")
        end
      end

      # 1. Cross-function typed rescue + inner ensure unwinding
      TraceLog.reset
      caught_code = begin
        middle_frame(true)
      rescue ex : NetError
        TraceLog.push("outer_net:#{ex.message}:#{ex.code}")
        ex.code
      else
        TraceLog.push("outer_else")
        0
      ensure
        TraceLog.push("outer_ensure")
      end
      ok_unwind = caught_code == 504 &&
                  TraceLog.events == "mid_begin,mid_ensure,outer_net:gateway_timeout:504,outer_ensure"

      # 2. Normal path triggers `else` + `ensure` (skipping `rescue`)
      TraceLog.reset
      ok_val = begin
        middle_frame(false)
      rescue
        TraceLog.push("bad_rescue")
        -9
      else
        TraceLog.push("ok_else")
        321
      ensure
        TraceLog.push("ok_ensure")
      end
      ok_else = ok_val == 321 && TraceLog.events == "mid_begin,mid_ensure,ok_else,ok_ensure"

      # 3. Early `return` and `break` run `ensure` and leave SPRAM exc_depth == 0
      TraceLog.reset
      r_val = early_return_with_ensure
      b_val = 5.times do |i|
        begin
          break 88 if i == 2
        ensure
          TraceLog.push("brk_ens_#{i}")
        end
      end
      ok_ret_brk = r_val == 77 && b_val == 88 &&
                   TraceLog.events == "ret_begin,ret_ensure,brk_ens_0,brk_ens_1,brk_ens_2"

      # 4. Per-fiber exception handler isolation
      ch = Channel(Int32).new(4)
      begin
        spawn do
          fib_res = begin
            raise "fiber_local_err"
            0
          rescue fex
            fex.message == "fiber_local_err" ? 91 : -1
          end
          ch.send(fib_res)
        end
        Citrine.yield
      rescue
        ch.send(-999)
      end
      ok_fiber_exc = ch.receive == 91

      if ok_unwind && ok_else && ok_ret_brk && ok_fiber_exc
        debug_puts "[CITRINE TEST] SPRAM Exceptions, Ensure Unwinding & Fiber Isolation: PASS"
      else
        debug_puts "[CITRINE TEST] Exc FAIL unw=#{ok_unwind} els=#{ok_else} rb=#{ok_ret_brk}(#{TraceLog.events}) fib=#{ok_fiber_exc}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] SPRAM Exceptions, Ensure Unwinding & Fiber Isolation: PASS")
  end

  it "executes first-class Proc closures, shared mutable captures, ProcPointer, and &block callbacks on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_first_class_procs_and_closures")
    tc.source(<<-'CR'
      def triple_num(x : Int32) : Int32
        x * 3
      end

      class Multiplier
        def initialize(@factor : Int32)
        end
        def scale(v : Int32) : Int32
          v * @factor
        end
      end

      def invoke_twice(seed : Int32, &callback : Int32 -> Int32) : Int32
        first = callback.call(seed)
        callback.call(first)
      end

      # 1. Shared mutable lexical environment across sibling closures + outer scope
      counter = 10
      add_proc = ->(delta : Int32) : Int32 {
        counter += delta
        counter
      }
      mul_proc = ->(k : Int32) : Int32 {
        counter *= k
        counter
      }

      r1 = add_proc.call(5)  # counter = 15
      r2 = mul_proc.call(2)  # counter = 30
      counter += 4           # outer mutates same Box -> 34
      r3 = add_proc.call(6)  # counter = 40
      ok_closure = r1 == 15 && r2 == 30 && r3 == 40 && counter == 40 && add_proc.arity == 1

      # 2. Array of Procs + ProcPointer (`->triple_num(Int32)` and `->obj.scale(Int32)`)
      m = Multiplier.new(7)
      fp_free = ->triple_num(Int32)
      fp_bound = ->m.scale(Int32)
      pipeline = [fp_free, fp_bound, ->(x : Int32) : Int32 { x + 2 }]
      val = 4
      pipeline.each do |step|
        val = step.call(val)
      end
      # 4 * 3 = 12; 12 * 7 = 84; 84 + 2 = 86
      ok_pipeline = val == 86

      # 3. Captured `&block` parameter + `&proc` forwarding
      twice_inline = invoke_twice(3) { |v| v * 2 + 1 } # 3 -> 7 -> 15
      twice_forwarded = invoke_twice(2, &fp_free)      # 2 -> 6 -> 18
      ok_block_arg = twice_inline == 15 && twice_forwarded == 18

      if ok_closure && ok_pipeline && ok_block_arg
        debug_puts "[CITRINE TEST] First-Class Procs, Lexical Closures & Block Callbacks: PASS"
      else
        debug_puts "[CITRINE TEST] Proc FAIL cls=#{ok_closure}(c=#{counter},r3=#{r3}) pipe=#{ok_pipeline}(v=#{val}) blk=#{ok_block_arg}(i=#{twice_inline},f=#{twice_forwarded})"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] First-Class Procs, Lexical Closures & Block Callbacks: PASS")
  end

  it "executes monomorphized user generics, flow-sensitive narrowing, record, getter?/property!, bare super, Enum#to_s, and pointerof on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("ps2_generics_narrowing_oop_intrinsics")
    tc.source(<<-'CR'
      enum CombatState
        Idle
        Charging = 5
        Firing
      end

      class Boxed(T)
        property value : T
        def initialize(@value : T)
        end
      end

      struct Pair(A, B)
        getter first : A
        getter second : B
        def initialize(@first : A, @second : B)
        end
      end

      record GridPos, x : Int32, y : Int32 = 10 do
        def manhattan : Int32
          @x.abs + @y.abs
        end
      end

      class Actor
        property hp : Int32 = 100, mp : Int32 = 40
        property? alive : Bool = true
        property! weapon : String

        def compute_damage(base : Int32, bonus : Int32) : Int32
          base + bonus
        end
      end

      class Boss < Actor
        getter rage_mult : Int32 = 3

        def compute_damage(base : Int32, bonus : Int32) : Int32
          # Bare `super` implicitly forwards `(base, bonus)`!
          super * @rage_mult
        end
      end

      def inspect_actor(a : Actor) : Int32
        if a.is_a?(Boss) && a.rage_mult == 3
          a.compute_damage(10, 5) + a.rage_mult
        else
          a.compute_damage(10, 5)
        end
      end

      def add_via_ptr(p : Pointer(Int32), delta : Int32)
        p.value = p.value + delta
      end

      {% if flag?(:ps2) %}
        PS2_FLAG_VAL = 64
      {% else %}
        PS2_FLAG_VAL = -1
      {% end %}

      # 1. Monomorphized generic class & struct (including type-inferred constructor & Float32 field!)
      bi = Boxed(Int32).new(42)
      bs = Boxed.new("PS2_GENERIC")
      p1 = Pair(Int32, String).new(7, "seven")
      p2 = Pair(Int32, String).new(7, "seven")
      pf = Pair(Float32, Int32).new(2.5_f32, 9)
      ok_gen = bi.value == 42 && bs.value == "PS2_GENERIC" &&
               p1 == p2 && p1.first == 7 && p1.second == "seven" &&
               (pf.first + 1.5_f32) == 4.0_f32 && pf.second == 9

      # 2. `record`, default properties, `property?`, `property!` (nil-raise + non-nil), bare `super`, and narrowing
      gp1 = GridPos.new(-3)
      gp2 = GridPos.new(-3, 10)
      boss = Boss.new
      nil_raised = begin
        _w = boss.weapon
        false
      rescue ex
        ex.message.includes?("Nil assertion")
      end
      boss.weapon = "HALBERD"
      narrowed_dmg = inspect_actor(boss) # (10 + 5) * 3 + 3 = 48

      maybe_str : String? = "NARROWED_OK"
      narrow_len = if maybe_str
                     maybe_str.bytesize
                   else
                     -1
                   end

      ok_oop = gp1 == gp2 && gp1.manhattan == 13 &&
               boss.hp == 100 && boss.mp == 40 && boss.alive? &&
               nil_raised && boss.weapon == "HALBERD" &&
               narrowed_dmg == 48 && narrow_len == 11

      # 3. `Enum#to_s`, `Enum#value`, `Enum.from_value`, `sizeof`, `instance_sizeof`, `pointerof`, and `{% if %}`
      st = CombatState.from_value(6)
      local_score = 100
      ptr = pointerof(local_score)
      add_via_ptr(ptr, 37)

      ok_intrinsics = st == CombatState::Firing &&
                      st.value == 6 &&
                      st.to_s == "Firing" &&
                      CombatState::Idle.to_s == "Idle" &&
                      sizeof(UInt8) == 1 &&
                      sizeof(Int32) == 4 &&
                      sizeof(GridPos) == 8 &&
                      instance_sizeof(Boss) >= 32 &&
                      local_score == 137 &&
                      PS2_FLAG_VAL == 64

      if ok_gen && ok_oop && ok_intrinsics
        debug_puts "[CITRINE TEST] Generics, Narrowing, Record, OOP, Enum & PointerOf: PASS"
      else
        debug_puts "[CITRINE TEST] Phase3 FAIL gen=#{ok_gen} oop=#{ok_oop}(nr=#{nil_raised},dmg=#{narrowed_dmg},nl=#{narrow_len}) int=#{ok_intrinsics}(st=#{st.to_s},sc=#{local_score},sz=#{sizeof(GridPos)})"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.should_have_output("[CITRINE TEST] Generics, Narrowing, Record, OOP, Enum & PointerOf: PASS")
  end
end
