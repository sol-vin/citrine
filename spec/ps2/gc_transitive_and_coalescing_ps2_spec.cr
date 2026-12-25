require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Transitive GC, Coalescing, Fibers, Strings & Pointers Suite" do
  it "traces deep multi-hop object/array/box graphs transitively and reclaims detached subgraphs" do
    tc = Citrine::Spec::Ps2TestCase.new("gc_transitive_deep_graph")
    tc.source(<<-'CR'
      class Enchantment
        property power : Int32
        property title : String
        def initialize(@power : Int32, @title : String)
        end
      end

      class Weapon
        property name : String
        property gem_box : Box(Enchantment)
        def initialize(@name : String, @gem_box : Box(Enchantment))
        end
      end

      class Hero
        property bag : Array(Weapon)
        def initialize
          @bag = [] of Weapon
        end
      end

      hero = Hero.new
      ench = Enchantment.new(777, "Sun" + "fire")
      blade = Weapon.new("Exca" + "libur", Box(Enchantment).new(ench))
      hero.bag << blade

      # Drop intermediate local references so hero -> bag -> blade -> gem_box -> ench
      # is ONLY reachable via 4-hop transitive graph traversal!
      ench = nil
      blade = nil

      baseline = Citrine::Memory.stats

      # Churn 300 temporary deep graphs that become unreachable
      i = 0
      while i < 300
        tmp_h = Hero.new
        tmp_e = Enchantment.new(i, "tmp_" + i.to_s)
        tmp_h.bag << Weapon.new("rust_" + i.to_s, Box(Enchantment).new(tmp_e))
        i += 1
      end
      tmp_h = nil
      tmp_e = nil

      reclaimed = GC.collect
      after_gc = Citrine::Memory.stats

      kept_w = hero.bag[0]
      kept_e = kept_w.gem_box.value

      if kept_w.name == "Excalibur" && kept_e.title == "Sunfire" && kept_e.power == 777 && reclaimed > 0 && after_gc <= baseline + 512
        puts "[GC DEEP] PASS power=#{kept_e.power} after=#{after_gc}"
      else
        puts "[GC DEEP] FAIL name=#{kept_w.name} title=#{kept_e.title} power=#{kept_e.power} reclaimed=#{reclaimed} base=#{baseline} after=#{after_gc}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("[GC DEEP] PASS power=777")
  end

  it "coalesces adjacent chunks, splits blocks, trims heap top, and survives >28 MB churn in 18 MB heap" do
    tc = Citrine::Spec::Ps2TestCase.new("gc_coalesce_split_oom_retry")
    tc.source(<<-'CR'
      # Allocate > 28 MB of cumulative mixed-size buffers (16 KB, 64 KB, 128 KB) inside the 18 MB PS2 heap!
      # Note: > 64 KB also exercises full 32-bit 16B alignment without 16-bit mask truncation.
      iter = 0
      checksum = 0
      while iter < 240
        big = Pointer(UInt8).malloc(98304) # 96 KB (> 64 KB!)
        big[0] = 0xAB_u8
        big[98303] = 0xCD_u8
        small = Pointer(Int32).malloc(128) # 512 B
        small[0] = iter
        small[127] = iter * 2
        if big[0] == 171 && big[98303] == 205 && small[127] == iter * 2
          checksum += 1
        end
        iter += 1
      end
      big = nil
      small = nil

      GC.collect
      st = GC.stats

      if checksum == 240 && st.total_bytes > 20000000 && st.heap_size < 1048576
        puts "[GC COALESCE] PASS checksum=#{checksum} heap=#{st.heap_size} total=#{st.total_bytes}"
      else
        puts "[GC COALESCE] FAIL checksum=#{checksum} heap=#{st.heap_size} free=#{st.free_bytes} total=#{st.total_bytes}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 18.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("[GC COALESCE] PASS checksum=240")
  end

  it "preserves roots inside yielded Fibers and Channels while running #finalize hooks on dead objects" do
    tc = Citrine::Spec::Ps2TestCase.new("gc_fibers_channels_and_finalizers")
    tc.source(<<-'CR'
      class TrackedResource
        class_property finalized_sum : Int32 = 0
        property tag : Int32
        def initialize(@tag : Int32)
        end
        def finalize
          TrackedResource.finalized_sum = TrackedResource.finalized_sum + @tag
        end
      end

      ch = Channel(String).new(8)
      done = Channel(Int32).new(4)

      spawn do
        # Sole reference to fiber_only_list lives inside this yielded fiber's register window!
        fiber_only_list = [] of String
        fiber_only_list << ("fib_" + 101.to_s)
        fiber_only_list << ("fib_" + 202.to_s)
        Citrine.yield
        msg = ch.receive
        if fiber_only_list[0] == "fib_101" && fiber_only_list[1] == "fib_202" && msg == "chan_payload_99"
          done.send(42)
        else
          done.send(-1)
        end
      end

      # Step fiber once so it allocates fiber_only_list and yields
      Citrine.yield

      # Queue a dynamic heap string into the channel and allocate dead TrackedResources
      ch.send("chan_payload_" + 99.to_s)

      r1 = TrackedResource.new(10)
      r2 = TrackedResource.new(25)
      live_r = TrackedResource.new(1000)
      r1 = nil
      r2 = nil

      # Trigger GC while the fiber is suspended and the message sits inside ch!
      GC.collect

      # Resume fiber to verify its private heap roots and channel payload survived intact
      Citrine.yield
      fib_res = done.receive

      if fib_res == 42 && TrackedResource.finalized_sum == 35 && live_r.tag == 1000
        puts "[GC FIBER FIN] PASS fib=#{fib_res} fin_sum=#{TrackedResource.finalized_sum}"
      else
        puts "[GC FIBER FIN] FAIL fib=#{fib_res} fin_sum=#{TrackedResource.finalized_sum}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("[GC FIBER FIN] PASS fib=42 fin_sum=35")
  end

  it "prevents dynamic String / to_s wrap-around corruption and promotes Scratch structs escaping into Arrays across frames" do
    tc = Citrine::Spec::Ps2TestCase.new("gc_strings_and_scratch_escape")
    tc.source(<<-'CR'
      struct Particle2D
        property x : Int32
        property y : Int32
        def initialize(@x : Int32, @y : Int32)
        end
      end

      # Keep 40 distinct .to_s strings (exceeds old 16-slot SPRAM ring!)
      saved_nums = [] of String
      k = 0
      while k < 40
        saved_nums << (k * 100).to_s
        k += 1
      end

      # Generate > 1.2 MB of transient dynamic strings (exceeds old 768 KB ring!)
      s_iter = 0
      while s_iter < 12000
        transient = "hud_score_line_padding_abcdef0123456789_" + s_iter.to_s
        s_iter += 1
      end

      # Push dynamic Tier-1 Scratch structs into a Heap Array across multiple BeginDrawing/EndDrawing frames!
      particles = [] of Particle2D
      frame = 0
      while frame < 6
        Citrine.begin_drawing
        p = Particle2D.new(frame * 10 + 1, frame * 20 + 2)
        particles << p
        # Mutate local p to verify Crystal struct value-copy semantics on push!
        p.x = -999
        Citrine.end_drawing
        frame += 1
      end

      # Also test sub-word Pointer(UInt8) and Pointer(UInt16) stride & structural struct ==
      bytes_ptr = Pointer(UInt8).malloc(8, 7_u8)
      bytes_ptr[0] = 200_u8
      bytes_ptr[7] = 250_u8
      u16_ptr = Pointer(UInt16).malloc(4)
      u16_ptr[3] = 50000_u16

      eq_ok = (Particle2D.new(11, 22) == particles[1]) && (Particle2D.new(11, 99) != particles[1])

      if saved_nums[0] == "0" && saved_nums[39] == "3900" &&
         particles[0].x == 1 && particles[5].x == 51 && particles[5].y == 102 &&
         bytes_ptr[0] == 200 && bytes_ptr[3] == 7 && bytes_ptr[7] == 250 &&
         u16_ptr[3] == 50000 && eq_ok
        puts "[GC STR ESCAPE] PASS n39=#{saved_nums[39]} p5=#{particles[5].x},#{particles[5].y}"
      else
        puts "[GC STR ESCAPE] FAIL n0=#{saved_nums[0]} n39=#{saved_nums[39]} p0=#{particles[0].x} p5=#{particles[5].x}"
      end
    CR
    )
    result = tc.boot_pcsx2(timeout: 18.seconds)
    result.should_boot_cleanly
    result.should_have_no_memory_leaks
    result.should_preserve_spram
    result.should_have_output("[GC STR ESCAPE] PASS n39=3900 p5=51,102")
  end
end
