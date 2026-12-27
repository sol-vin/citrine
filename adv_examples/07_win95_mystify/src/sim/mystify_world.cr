# Classic Windows 95 "Mystify Your Mind" Polygon & Phosphor Trail Simulation
# Enhanced for PlayStation 2 with GS hardware additive phosphor trails AND a
# 3D Perspective Neon Depth-Ribbon Tunnel mode! Zero steady-state heap allocations.

require "citrine"
require "citrine/rng"
require "../config"
require "./clock"

module MystifySim
  class MystifyWorld
    # 3D Depth-Ribbon SoA buffers (used when `mode_3d` is active)
    getter rib_vx : Pointer(Float32)
    getter rib_vy : Pointer(Float32)
    getter rib_vz : Pointer(Float32)
    getter rib_col : Pointer(UInt32)
    getter rib_idx : Pointer(Int32)
    getter rib_desc : Pointer(UInt32)
    getter rib_tri_count : Int32

    getter clock : SimClock
    getter frame_count : Int32
    getter initial_seed : UInt32
    getter vert_count : Int32
    getter active_polys : Int32
    getter mode_3d : Bool
    getter auto_cycle : Bool
    getter show_hud : Bool
    getter bounces_total : Int32

    getter canaries_ok : Bool
    getter last_live_bytes : Int32
    getter last_gc_cycles : Int32
    getter last_explicit_allocs : Int32

    # Active vertex kinematics: [poly * MAX_VERTS + v]
    @px : Pointer(Float32)
    @py : Pointer(Float32)
    @vx : Pointer(Float32)
    @vy : Pointer(Float32)
    @hue : Pointer(Float32)
    @hue_vel : Pointer(Float32)

    # Ring-buffered trail history: [(poly * TRAIL_DEPTH + slot) * MAX_VERTS + v]
    @hist_x : Pointer(Float32)
    @hist_y : Pointer(Float32)
    @hist_hue : Pointer(Float32) # [poly * TRAIL_DEPTH + slot]
    @head_slot : Int32
    @filled_depth : Int32
    @mode_timer : Int32

    @rng : Citrine::RNG::PRNG
    @channel : Citrine::Channel(Int32)
    @freed : Bool

    def initialize(seed : UInt32 = 0_u32)
      hw_seed = seed != 0_u32 ? seed : (Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^ Citrine.cpu_cycles)
      hw_seed = 0x4D595354_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      pv = Config::NUM_POLYS * Config::MAX_VERTS
      @px = Pointer(Float32).malloc(pv, 320.0_f32)
      @py = Pointer(Float32).malloc(pv, 224.0_f32)
      @vx = Pointer(Float32).malloc(pv, 3.0_f32)
      @vy = Pointer(Float32).malloc(pv, 2.5_f32)
      @hue = Pointer(Float32).malloc(Config::NUM_POLYS, 0.0_f32)
      @hue_vel = Pointer(Float32).malloc(Config::NUM_POLYS, 0.5_f32)

      hv = Config::NUM_POLYS * Config::TRAIL_DEPTH * Config::MAX_VERTS
      @hist_x = Pointer(Float32).malloc(hv, 320.0_f32)
      @hist_y = Pointer(Float32).malloc(hv, 224.0_f32)
      @hist_hue = Pointer(Float32).malloc(Config::NUM_POLYS * Config::TRAIL_DEPTH, 0.0_f32)

      @rib_vx = Pointer(Float32).malloc(Config::MAX_RIBBON_VERTS, 0.0_f32)
      @rib_vy = Pointer(Float32).malloc(Config::MAX_RIBBON_VERTS, 0.0_f32)
      @rib_vz = Pointer(Float32).malloc(Config::MAX_RIBBON_VERTS, 10.0_f32)
      @rib_col = Pointer(UInt32).malloc(Config::MAX_RIBBON_VERTS, 0_u32)
      @rib_idx = Pointer(Int32).malloc(Config::MAX_RIBBON_TRIS * 3, 0)
      @rib_desc = Pointer(UInt32).malloc(8, 0_u32)
      @rib_tri_count = 0

      @clock = SimClock.new
      @frame_count = 0
      # Classic Win95 Mystify uses 4-vertex quadrilaterals by default (randomized 4..5 for variety!)
      @vert_count = 4 + (@rng.next_int(0, 2) == 2 ? 1 : 0)
      @active_polys = 3
      @mode_3d = false
      @auto_cycle = true
      @show_hud = true
      @bounces_total = 0
      @head_slot = 0
      @filled_depth = 0
      @mode_timer = 0

      @canaries_ok = true
      @last_live_bytes = 0
      @last_gc_cycles = 0
      @last_explicit_allocs = 0
      @channel = Citrine::Channel(Int32).new(8)
      @freed = false

      @rib_desc[0] = Config::MAX_RIBBON_VERTS.to_u32
      @rib_desc[1] = 0_u32
      @rib_desc[2] = @rib_vx.address.to_u32
      @rib_desc[3] = @rib_vy.address.to_u32
      @rib_desc[4] = @rib_vz.address.to_u32
      @rib_desc[5] = @rib_col.address.to_u32
      @rib_desc[6] = @rib_idx.address.to_u32
      @rib_desc[7] = 12_u32 # flags = 4 (Gouraud IIP) | 8 (Alpha Blend ABE)

      randomize_polygons
      # Pre-warm 18 frames of trail so screen opens with lush flowing trails immediately!
      w = 0
      while w < 18
        advance_kinematics
        record_trail_snapshot
        w += 1
      end
      rebuild_3d_ribbons if @mode_3d
      sample_hardware_memory
      start_telemetry_fiber
    end

    def trail_depth : Int32
      @filled_depth
    end

    # Reads trail vertex `(x, y)` for `poly` at `age` (`0` = newest head, `trail_depth - 1` = oldest tail)
    def trail_x(poly : Int32, age : Int32, v : Int32) : Float32
      slot = (@head_slot - age + Config::TRAIL_DEPTH) % Config::TRAIL_DEPTH
      @hist_x[(poly * Config::TRAIL_DEPTH + slot) * Config::MAX_VERTS + v]
    end

    def trail_y(poly : Int32, age : Int32, v : Int32) : Float32
      slot = (@head_slot - age + Config::TRAIL_DEPTH) % Config::TRAIL_DEPTH
      @hist_y[(poly * Config::TRAIL_DEPTH + slot) * Config::MAX_VERTS + v]
    end

    def trail_hue(poly : Int32, age : Int32) : Float32
      slot = (@head_slot - age + Config::TRAIL_DEPTH) % Config::TRAIL_DEPTH
      @hist_hue[poly * Config::TRAIL_DEPTH + slot]
    end

    def randomize_polygons
      base_hue = @rng.next_f32 * 360.0_f32
      p = 0
      while p < Config::NUM_POLYS
        @hue[p] = base_hue + p.to_f32 * 118.0_f32
        @hue[p] -= 360.0_f32 if @hue[p] >= 360.0_f32
        @hue_vel[p] = 0.55_f32 + @rng.next_f32 * 0.55_f32

        v = 0
        while v < Config::MAX_VERTS
          idx = p * Config::MAX_VERTS + v
          @px[idx] = Config::MIN_X + 30.0_f32 + @rng.next_f32 * (Config::MAX_X - Config::MIN_X - 60.0_f32)
          @py[idx] = Config::MIN_Y + 30.0_f32 + @rng.next_f32 * (Config::MAX_Y - Config::MIN_Y - 60.0_f32)
          spd_x = 2.4_f32 + @rng.next_f32 * 3.1_f32
          spd_y = 2.2_f32 + @rng.next_f32 * 2.9_f32
          @vx[idx] = @rng.next_int(0, 1) == 0 ? spd_x : -spd_x
          @vy[idx] = @rng.next_int(0, 1) == 0 ? spd_y : -spd_y
          v += 1
        end
        p += 1
      end
      @filled_depth = 0
      @head_slot = 0
    end

    private def advance_kinematics
      p = 0
      while p < @active_polys
        h = @hue[p] + @hue_vel[p]
        h -= 360.0_f32 if h >= 360.0_f32
        @hue[p] = h

        v = 0
        while v < @vert_count
          idx = p * Config::MAX_VERTS + v
          nx = @px[idx] + @vx[idx]
          ny = @py[idx] + @vy[idx]

          if nx <= Config::MIN_X
            nx = Config::MIN_X + (Config::MIN_X - nx)
            @vx[idx] = @vx[idx].abs
            @bounces_total += 1
          elsif nx >= Config::MAX_X
            nx = Config::MAX_X - (nx - Config::MAX_X)
            @vx[idx] = -@vx[idx].abs
            @bounces_total += 1
          end

          if ny <= Config::MIN_Y
            ny = Config::MIN_Y + (Config::MIN_Y - ny)
            @vy[idx] = @vy[idx].abs
            @bounces_total += 1
          elsif ny >= Config::MAX_Y
            ny = Config::MAX_Y - (ny - Config::MAX_Y)
            @vy[idx] = -@vy[idx].abs
            @bounces_total += 1
          end

          @px[idx] = nx
          @py[idx] = ny
          v += 1
        end
        p += 1
      end
    end

    private def record_trail_snapshot
      @head_slot = (@head_slot + 1) % Config::TRAIL_DEPTH
      @filled_depth += 1 if @filled_depth < Config::TRAIL_DEPTH

      p = 0
      while p < Config::NUM_POLYS
        @hist_hue[p * Config::TRAIL_DEPTH + @head_slot] = @hue[p]
        base = (p * Config::TRAIL_DEPTH + @head_slot) * Config::MAX_VERTS
        pbase = p * Config::MAX_VERTS
        v = 0
        while v < Config::MAX_VERTS
          @hist_x[base + v] = @px[pbase + v]
          @hist_y[base + v] = @py[pbase + v]
          v += 1
        end
        p += 1
      end
    end

    def step_frame
      @clock.begin_frame
      @frame_count += 1
      @mode_timer += 1

      if Citrine.button_pressed?(0, Button::Select)
        @show_hud = !@show_hud
      end
      if Citrine.button_pressed?(0, Button::Triangle)
        @mode_3d = !@mode_3d
        @auto_cycle = false
        @mode_timer = 0
      end
      if Citrine.button_pressed?(0, Button::Circle)
        @vert_count += 1
        @vert_count = 4 if @vert_count > Config::MAX_VERTS
      end
      if Citrine.button_pressed?(0, Button::Cross)
        randomize_polygons
        w = 0
        while w < 12
          advance_kinematics
          record_trail_snapshot
          w += 1
        end
      end

      if @auto_cycle && @mode_timer >= Config::MODE_CYCLE_FRAMES
        @mode_timer = 0
        @mode_3d = !@mode_3d
      end

      advance_kinematics
      record_trail_snapshot
      rebuild_3d_ribbons if @mode_3d

      if @frame_count % Config::HEARTBEAT_INTERVAL == 0
        if @channel.count < @channel.capacity
          @channel.send(@frame_count)
        end
        Citrine.yield
      end
    end

    # Converts HSV (`h` in 0..360, `s` in 0..1, `v` in 0..1) into packed PS2 GS ABGR32 word
    def self.hsv_packed(h : Float32, s : Float32, v : Float32, a_ps2 : Int32) : UInt32
      wh = h
      while wh >= 360.0_f32
        wh -= 360.0_f32
      end
      while wh < 0.0_f32
        wh += 360.0_f32
      end
      sec = (wh / 60.0_f32).to_i32
      f = (wh / 60.0_f32) - sec.to_f32
      p = v * (1.0_f32 - s)
      q = v * (1.0_f32 - s * f)
      t = v * (1.0_f32 - s * (1.0_f32 - f))

      rf = 0.0_f32; gf = 0.0_f32; bf = 0.0_f32
      if sec == 0
        rf = v; gf = t; bf = p
      elsif sec == 1
        rf = q; gf = v; bf = p
      elsif sec == 2
        rf = p; gf = v; bf = t
      elsif sec == 3
        rf = p; gf = q; bf = v
      elsif sec == 4
        rf = t; gf = p; bf = v
      else
        rf = v; gf = p; bf = q
      end

      ri = (rf * 255.0_f32).to_i32
      gi = (gf * 255.0_f32).to_i32
      bi = (bf * 255.0_f32).to_i32
      ri = 255 if ri > 255
      gi = 255 if gi > 255
      bi = 255 if bi > 255
      (a_ps2.to_u32 << 24) | (bi.to_u32 << 16) | (gi.to_u32 << 8) | ri.to_u32
    end

    def self.hsv_color(h : Float32, s : Float32, v : Float32, alpha : Int32 = 255) : Color
      pk = hsv_packed(h, s, v, 0x80)
      Color.new((pk & 0xFF_u32).to_u8, ((pk >> 8) & 0xFF_u32).to_u8, ((pk >> 16) & 0xFF_u32).to_u8, alpha.to_u8)
    end

    # Maps the 2D bouncing polygon history into a 3D perspective neon ribbon tunnel!
    private def rebuild_3d_ribbons
      depth = @filled_depth
      if depth < 2
        @rib_tri_count = 0
        @rib_desc[1] = 0_u32
        return
      end

      vc = @vert_count
      v_cursor = 0
      t_cursor = 0

      p = 0
      while p < @active_polys
        p_vbase = v_cursor
        age = 0
        while age < depth
          fade = 1.0_f32 - (age.to_f32 / depth.to_f32)
          glow = fade * fade
          h = trail_hue(p, age)
          sat = age == 0 ? 0.52_f32 : 0.88_f32
          val = 0.16_f32 + glow * 0.84_f32
          a_ps2 = (14.0_f32 + glow * 94.0_f32).to_i32
          c_u32 = MystifyWorld.hsv_packed(h, sat, val, a_ps2)
          z3d = 7.5_f32 + age.to_f32 * 1.15_f32

          v = 0
          while v < vc
            sx = trail_x(p, age, v)
            sy = trail_y(p, age, v)
            # Project screen [18..622]x[36..434] into 3D world space [-7.5..+7.5]x[-5.0..+5.0]
            @rib_vx[v_cursor] = (sx - 320.0_f32) * 0.0235_f32
            @rib_vy[v_cursor] = (235.0_f32 - sy) * 0.0235_f32
            @rib_vz[v_cursor] = z3d
            @rib_col[v_cursor] = c_u32
            v_cursor += 1
            v += 1
          end
          age += 1
        end

        age = 0
        while age < depth - 1
          r0 = p_vbase + age * vc
          r1 = r0 + vc
          v = 0
          while v < vc
            vn = (v + 1) % vc
            a = r0 + v
            b = r0 + vn
            c = r1 + vn
            d = r1 + v
            ti = t_cursor * 3
            @rib_idx[ti] = a; @rib_idx[ti + 1] = b; @rib_idx[ti + 2] = c
            @rib_idx[ti + 3] = a; @rib_idx[ti + 4] = c; @rib_idx[ti + 5] = d
            t_cursor += 2
            v += 1
          end
          age += 1
        end
        p += 1
      end

      @rib_tri_count = t_cursor
      @rib_desc[0] = v_cursor.to_u32
      @rib_desc[1] = t_cursor.to_u32
    end

    def sample_hardware_memory
      c0 = Pointer(UInt32).new(0x70000000_u32)[0]
      c1 = Pointer(UInt32).new(0x70003000_u32)[0]
      c2 = Pointer(UInt32).new(0x70003FFC_u32)[0]
      c3 = Pointer(UInt32).new(0x0047FFF0_u32)[0]
      c4 = Pointer(UInt32).new(0x01F00000_u32)[0]
      @canaries_ok = (c0 == 0xDEADBEEF_u32) && (c1 == 0xCAFEBABE_u32) && (c2 == 0xDEADC0DE_u32) &&
                     (c3 == 0xC1725C2A_u32) && (c4 == 0xBEEFCAFE_u32)
      heap_top = Pointer(UInt32).new(0x7000008C_u32)[0]
      free_b = Pointer(UInt32).new(0x700000B4_u32)[0]
      mapped = heap_top >= 0x00A00000_u32 ? (heap_top - 0x00A00000_u32) : 0_u32
      @last_live_bytes = mapped > free_b ? (mapped - free_b).to_i32 : 0
      @last_gc_cycles = Pointer(UInt32).new(0x700000B8_u32)[0].to_i32
      @last_explicit_allocs = Pointer(UInt32).new(0x700000BC_u32)[0].to_i32
    end

    private def start_telemetry_fiber
      Citrine.spawn do
        while true
          if tick = @channel.try_receive
            sample_hardware_memory
            c_str = @canaries_ok ? "OK" : "FAIL"
            hh = @clock.hours; mm = @clock.minutes; ss = @clock.seconds
            h0 = hh // 10; h1 = hh % 10; m0 = mm // 10; m1 = mm % 10; s0 = ss // 10; s1 = ss % 10
            m_num = @mode_3d ? 1 : 0
            Citrine.make_vm_context(:mystify_telemetry) do
              msg = "[SOAK] FRAME=#{tick} POLYS=#{@active_polys} VERTS=#{@vert_count} BOUNCES=#{@bounces_total} MODE3D=#{m_num} SEED=#{@initial_seed} LIVE_B=#{@last_live_bytes} GC=#{@last_gc_cycles} EXPM=#{@last_explicit_allocs} CANARY=#{c_str} TIME=#{h0}#{h1}:#{m0}#{m1}:#{s0}#{s1} FPS=#{@clock.fps} EE_PCT=#{@clock.ee_load_pct}"
              debug_puts msg
            end
          else
            Citrine.yield
          end
        end
      end
    end

    def free
      return if @freed
      @freed = true
      @px.free; @py.free; @vx.free; @vy.free; @hue.free; @hue_vel.free
      @hist_x.free; @hist_y.free; @hist_hue.free
      @rib_vx.free; @rib_vy.free; @rib_vz.free; @rib_col.free; @rib_idx.free; @rib_desc.free
    end
  end
end
