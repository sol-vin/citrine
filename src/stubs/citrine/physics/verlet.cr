# Citrine PS2 High-Performance Verlet Physics Subsystem
# Modular engine abstraction - require "citrine/physics/verlet"
#
# Designed for the PlayStation 2 Emotion Engine (294.912 MHz MIPS R5900 + COP1 FPU):
# - Structure-of-Arrays (SoA) backed by Tier-3 atomic `Pointer(Float32)` / `Pointer(Int32)` buffers
#   (`FLAG_NO_SCAN`: zero GC traversal overhead, 16-byte aligned, contiguous cache lines)
# - Zero per-frame heap allocations (0.0 B/frame steady-state churn)
# - COP2 / VU0 Macro Mode 4-wide FP SIMD integration (`Citrine::Hardware::VU0.verlet_integrate_soa`)
# - 128-bit MMI + native R5900 Uniform Spatial Hash Grid (`Citrine::Hardware::VU0.spatial_grid_step`)

require "../hardware/vu0"

module Citrine
  module Physics
    # High-throughput Structure-of-Arrays pool of Verlet-integrated circular bodies.
    # Slots are recycled in O(1) via an internal free-index stack so long-running
    # spawn/despawn simulations never allocate or fragment managed heap memory.
    class VerletPool
      getter capacity : Int32
      getter active_count : Int32
      getter x : Pointer(Float32)
      getter y : Pointer(Float32)
      getter old_x : Pointer(Float32)
      getter old_y : Pointer(Float32)
      getter ax : Pointer(Float32)
      getter ay : Pointer(Float32)
      getter radius : Pointer(Float32)
      getter dist_moved : Pointer(Float32)
      getter active : Pointer(Int32)
      getter color_idx : Pointer(Int32)
      getter age_frames : Pointer(Int32)
      getter soa_desc : Pointer(UInt32)

      @free_stack : Pointer(Int32)
      @free_top : Int32
      @freed : Bool

      def initialize(@capacity : Int32 = 48)
        @active_count = 0
        @free_top = @capacity
        @freed = false

        # Pad SoA buffers to a multiple of 4 elements (16 bytes) for safe COP2/VU0 LQC2/SQC2 SIMD loads/stores
        padded = (@capacity + 3) & ~3
        @x = Pointer(Float32).malloc(padded, 0.0_f32)
        @y = Pointer(Float32).malloc(padded, 0.0_f32)
        @old_x = Pointer(Float32).malloc(padded, 0.0_f32)
        @old_y = Pointer(Float32).malloc(padded, 0.0_f32)
        @ax = Pointer(Float32).malloc(padded, 0.0_f32)
        @ay = Pointer(Float32).malloc(padded, 0.0_f32)
        @radius = Pointer(Float32).malloc(padded, 7.0_f32)
        @dist_moved = Pointer(Float32).malloc(padded, 0.0_f32)
        @active = Pointer(Int32).malloc(padded, 0)
        @color_idx = Pointer(Int32).malloc(padded, 0)
        @age_frames = Pointer(Int32).malloc(padded, 0)
        @free_stack = Pointer(Int32).malloc(@capacity, 0)

        # 16B-aligned native descriptor passed to COP2/VU0 and MMI subroutines
        @soa_desc = Pointer(UInt32).malloc(12, 0_u32)
        @soa_desc[0] = @capacity.to_u32
        @soa_desc[1] = (@x.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[2] = (@y.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[3] = (@old_x.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[4] = (@old_y.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[5] = (@ax.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[6] = (@ay.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[7] = (@dist_moved.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[8] = (@active.address & 0xFFFFFFFF_u32).to_u32
        @soa_desc[9] = (@radius.address & 0xFFFFFFFF_u32).to_u32

        i = 0
        while i < @capacity
          @free_stack[i] = (@capacity - 1) - i
          i += 1
        end
      end

      def full? : Bool
        @free_top <= 0
      end

      def active?(idx : Int32) : Bool
        return false if idx < 0 || idx >= @capacity
        @active[idx] != 0
      end

      # Acquires a pooled slot in O(1) and initializes its Verlet kinematics.
      # Returns the slot index (`0...capacity`), or `-1` if the pool is full.
      def spawn(
        px : Float32,
        py : Float32,
        vx : Float32,
        vy : Float32,
        rad : Float32,
        color_id : Int32 = 0,
      ) : Int32
        return -1 if @free_top <= 0
        @free_top -= 1
        idx = @free_stack[@free_top]

        @x[idx] = px
        @y[idx] = py
        @old_x[idx] = px - vx
        @old_y[idx] = py - vy
        @ax[idx] = 0.0_f32
        @ay[idx] = 0.0_f32
        @radius[idx] = rad
        @dist_moved[idx] = 0.0_f32
        @active[idx] = 1
        @color_idx[idx] = color_id
        @age_frames[idx] = 0
        @active_count += 1
        idx
      end

      # Releases an active slot back to the O(1) free stack.
      def despawn(idx : Int32) : Bool
        return false if idx < 0 || idx >= @capacity
        return false if @active[idx] == 0

        @active[idx] = 0
        @x[idx] = 0.0_f32
        @y[idx] = 0.0_f32
        @old_x[idx] = 0.0_f32
        @old_y[idx] = 0.0_f32
        @ax[idx] = 0.0_f32
        @ay[idx] = 0.0_f32
        @free_stack[@free_top] = idx
        @free_top += 1
        @active_count -= 1
        true
      end

      # Advances all active bodies by one Verlet substep under constant acceleration `(gx, gy)`.
      # Uses 4-wide COP2/VU0 Macro Mode SIMD on PS2 hardware, with a scalar Crystal fallback on host.
      def integrate_substep(
        dt_sq : Float32,
        gx : Float32,
        gy : Float32,
        damping : Float32 = 0.996_f32,
        max_step : Float32 = 5.5_f32,
      )
        if Citrine::Hardware::VU0.verlet_integrate_soa(@soa_desc, dt_sq, gx, gy, damping, max_step) != 0
          return
        end

        max_sq = max_step * max_step
        cap = @capacity
        px = @x
        py = @y
        pox = @old_x
        poy = @old_y
        pax = @ax
        pay = @ay
        pdist = @dist_moved
        pa = @active
        i = 0
        while i < cap
          if pa[i] != 0
            cx = px[i]
            cy = py[i]
            vx = (cx - pox[i]) * damping
            vy = (cy - poy[i]) * damping

            v_sq = vx * vx + vy * vy
            if v_sq > max_sq
              scale = max_step / Math.sqrt(v_sq)
              vx *= scale
              vy *= scale
            end

            nx = cx + vx + (pax[i] + gx) * dt_sq
            ny = cy + vy + (pay[i] + gy) * dt_sq

            pox[i] = cx
            poy[i] = cy
            px[i] = nx
            py[i] = ny
            pax[i] = 0.0_f32
            pay[i] = 0.0_f32
            pdist[i] = pdist[i] + (nx - cx).abs + (ny - cy).abs
          end
          i += 1
        end
      end

      # Increments age counter once per frame for every active body.
      def advance_ages
        cap = @capacity
        pa = @active
        ages = @age_frames
        i = 0
        while i < cap
          if pa[i] != 0
            ages[i] = ages[i] + 1
          end
          i += 1
        end
      end

      # Explicitly frees all Tier-3 atomic backing buffers (safe to call multiple times).
      def free
        return if @freed
        @freed = true
        @x.free
        @y.free
        @old_x.free
        @old_y.free
        @ax.free
        @ay.free
        @radius.free
        @dist_moved.free
        @active.free
        @color_idx.free
        @age_frames.free
        @free_stack.free
        @soa_desc.free
      end

      def finalize
        free
      end
    end

    # Flat uniform spatial hash grid backed by two atomic `Pointer(Int32)` arrays.
    # Enables O(N) circle-circle broadphase collision resolution with zero per-frame allocations.
    class SpatialHashGrid
      getter cols : Int32
      getter rows : Int32
      getter cell_size : Float32
      getter origin_x : Float32
      getter origin_y : Float32

      @inv_cell : Float32
      @total_cells : Int32
      @cell_head : Pointer(Int32)
      @next_idx : Pointer(Int32)
      @grid_desc : Pointer(UInt32)
      @max_bodies : Int32
      @freed : Bool

      def initialize(
        @cols : Int32,
        @rows : Int32,
        @cell_size : Float32,
        @max_bodies : Int32,
        @origin_x : Float32 = 0.0_f32,
        @origin_y : Float32 = 0.0_f32,
      )
        @inv_cell = 1.0_f32 / @cell_size
        @total_cells = @cols * @rows
        padded_cells = (@total_cells + 3) & ~3
        @cell_head = Pointer(Int32).malloc(padded_cells, -1)
        @next_idx = Pointer(Int32).malloc(@max_bodies, -1)

        @grid_desc = Pointer(UInt32).malloc(8, 0_u32)
        @grid_desc[0] = @cols.to_u32
        @grid_desc[1] = @rows.to_u32
        @grid_desc[2] = @total_cells.to_u32
        f_desc = Pointer(Float32).new(@grid_desc.address)
        f_desc[3] = @origin_x
        f_desc[4] = @origin_y
        f_desc[5] = @inv_cell
        @grid_desc[6] = (@cell_head.address & 0xFFFFFFFF_u32).to_u32
        @grid_desc[7] = (@next_idx.address & 0xFFFFFFFF_u32).to_u32
        @freed = false
      end

      # Rebuilds the grid and resolves all 3x3 neighborhood circle collisions in one call.
      # Uses native 128-bit MMI clear + R5900/COP1 solver on PS2, with Crystal fallback on host.
      def step(pool : VerletPool, response : Float32 = 0.82_f32)
        if Citrine::Hardware::VU0.spatial_grid_step(@grid_desc, pool.soa_desc, response) != 0
          return
        end
        rebuild(pool)
        resolve_collisions(pool, response)
      end

      # Clears cell heads and inserts every active body from `pool`.
      def rebuild(pool : VerletPool)
        tc = @total_cells
        c = 0
        while c < tc
          @cell_head[c] = -1
          c += 1
        end

        cap = pool.capacity
        i = 0
        while i < cap
          if pool.active[i] != 0
            gx = ((pool.x[i] - @origin_x) * @inv_cell).to_i32
            gy = ((pool.y[i] - @origin_y) * @inv_cell).to_i32
            gx = 0 if gx < 0
            gx = @cols - 1 if gx >= @cols
            gy = 0 if gy < 0
            gy = @rows - 1 if gy >= @rows
            cell = gy * @cols + gx
            @next_idx[i] = @cell_head[cell]
            @cell_head[cell] = i
          else
            @next_idx[i] = -1
          end
          i += 1
        end
      end

      # Resolves all overlapping active circle pairs in the 3x3 cell neighborhood.
      def resolve_collisions(pool : VerletPool, response : Float32 = 0.82_f32)
        cap = pool.capacity
        px = pool.x
        py = pool.y
        pr = pool.radius
        pa = pool.active

        i = 0
        while i < cap
          if pa[i] != 0
            xi = px[i]
            yi = py[i]
            ri = pr[i]

            cx = ((xi - @origin_x) * @inv_cell).to_i32
            cy = ((yi - @origin_y) * @inv_cell).to_i32
            cx = 0 if cx < 0
            cx = @cols - 1 if cx >= @cols
            cy = 0 if cy < 0
            cy = @rows - 1 if cy >= @rows

            min_gx = cx > 0 ? cx - 1 : 0
            max_gx = cx < @cols - 1 ? cx + 1 : @cols - 1
            min_gy = cy > 0 ? cy - 1 : 0
            max_gy = cy < @rows - 1 ? cy + 1 : @rows - 1

            ny = min_gy
            while ny <= max_gy
              row_off = ny * @cols
              nx_cell = min_gx
              while nx_cell <= max_gx
                j = @cell_head[row_off + nx_cell]
                while j >= 0
                  if j > i
                    dx = px[i] - px[j]
                    dy = py[i] - py[j]
                    min_d = ri + pr[j]
                    dist_sq = dx * dx + dy * dy

                    if dist_sq < min_d * min_d
                      if dist_sq > 0.0001_f32
                        dist = Math.sqrt(dist_sq)
                        overlap = (min_d - dist) * 0.5_f32 * response
                        inv_d = 1.0_f32 / dist
                        ox = dx * inv_d * overlap
                        oy = dy * inv_d * overlap
                        px[i] = px[i] + ox
                        py[i] = py[i] + oy
                        px[j] = px[j] - ox
                        py[j] = py[j] - oy
                      else
                        # Coincident centers fallback separation
                        sep = min_d * 0.5_f32
                        px[i] = px[i] + sep
                        px[j] = px[j] - sep
                      end
                    end
                  end
                  j = @next_idx[j]
                end
                nx_cell += 1
              end
              ny += 1
            end
          end
          i += 1
        end
      end

      def free
        return if @freed
        @freed = true
        @cell_head.free
        @next_idx.free
        @grid_desc.free
      end
    end

    # Analytical collision helpers for VerletPool bodies against static circles and rotating capsules.
    module VerletCollision
      # Resolves circle body `i` against a static circular obstacle `(ox, oy, obs_r)`.
      def self.resolve_circle_obstacle(
        pool : VerletPool,
        i : Int32,
        ox : Float32,
        oy : Float32,
        obs_r : Float32,
        bounce : Float32 = 0.55_f32,
      ) : Bool
        bx = pool.x[i]
        by = pool.y[i]
        dx = bx - ox
        dy = by - oy
        min_d = pool.radius[i] + obs_r
        dist_sq = dx * dx + dy * dy
        return false if dist_sq >= min_d * min_d

        if dist_sq > 0.0001_f32
          dist = Math.sqrt(dist_sq)
          inv_d = 1.0_f32 / dist
          nx = dx * inv_d
          ny = dy * inv_d
        else
          nx = 0.0_f32
          ny = -1.0_f32
        end

        vx = bx - pool.old_x[i]
        vy = by - pool.old_y[i]

        new_x = ox + nx * min_d
        new_y = oy + ny * min_d
        pool.x[i] = new_x
        pool.y[i] = new_y

        vn = vx * nx + vy * ny
        if vn < 0.0_f32
          imp = (1.0_f32 + bounce) * vn
          vx -= imp * nx
          vy -= imp * ny
        end

        pool.old_x[i] = new_x - vx
        pool.old_y[i] = new_y - vy
        true
      end

      # Resolves circle body `i` against a rotating capsule blade spanning `(ax, ay) -> (bx, by)`
      # with half-thickness `cap_r`, rotating around `(pivot_x, pivot_y)` at `omega_substep` rad/substep.
      # Transfers kinematic tangential velocity from the blade into the ball's implicit Verlet velocity.
      def self.resolve_kinematic_capsule(
        pool : VerletPool,
        i : Int32,
        ax : Float32,
        ay : Float32,
        bx : Float32,
        by : Float32,
        cap_r : Float32,
        pivot_x : Float32,
        pivot_y : Float32,
        omega_substep : Float32,
        bounce : Float32 = 0.62_f32,
        tangential_grip : Float32 = 0.28_f32,
      ) : Bool
        px = pool.x[i]
        py = pool.y[i]

        abx = bx - ax
        aby = by - ay
        ab_len_sq = abx * abx + aby * aby
        return false if ab_len_sq <= 0.0001_f32

        t = ((px - ax) * abx + (py - ay) * aby) / ab_len_sq
        t = 0.0_f32 if t < 0.0_f32
        t = 1.0_f32 if t > 1.0_f32

        qx = ax + abx * t
        qy = ay + aby * t

        dx = px - qx
        dy = py - qy
        min_d = pool.radius[i] + cap_r
        dist_sq = dx * dx + dy * dy
        return false if dist_sq >= min_d * min_d

        if dist_sq > 0.0001_f32
          dist = Math.sqrt(dist_sq)
          inv_d = 1.0_f32 / dist
          nx = dx * inv_d
          ny = dy * inv_d
        else
          # Perpendicular fallback along blade normal
          inv_l = 1.0_f32 / Math.sqrt(ab_len_sq)
          nx = -aby * inv_l
          ny = abx * inv_l
        end

        # Current implicit substep velocity
        vx = px - pool.old_x[i]
        vy = py - pool.old_y[i]

        # Push out of capsule
        new_x = qx + nx * min_d
        new_y = qy + ny * min_d
        pool.x[i] = new_x
        pool.y[i] = new_y

        # Kinematic velocity of the spinning blade at contact point Q:
        # In screen coords (+X right, +Y down), clockwise rotation by +omega gives v = (-ry * omega, rx * omega)
        rx = qx - pivot_x
        ry = qy - pivot_y
        bvx = -ry * omega_substep
        bvy = rx * omega_substep

        rvx = vx - bvx
        rvy = vy - bvy
        rv_n = rvx * nx + rvy * ny

        if rv_n < 0.0_f32
          imp = (1.0_f32 + bounce) * rv_n
          rvx -= imp * nx
          rvy -= imp * ny

          # Tangential friction drags ball along spinning paddle
          tx = -ny
          ty = nx
          rv_t = rvx * tx + rvy * ty
          rvx -= rv_t * tangential_grip * tx
          rvy -= rv_t * tangential_grip * ty
        end

        out_vx = rvx + bvx
        out_vy = rvy + bvy
        pool.old_x[i] = new_x - out_vx
        pool.old_y[i] = new_y - out_vy
        true
      end
    end
  end
end
