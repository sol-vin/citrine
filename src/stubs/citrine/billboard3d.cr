# Citrine 3D Billboard, Y-Billboard & Depth-Sorted Sprite Subsystem
# Modular engine abstraction - require "citrine/billboard3d"

require "../citrine"
require "./math"
require "./draw3d"
require "./gl"

module Citrine
  # Hardware perspective-correct `STQ` 3D billboard & cylindrical Y-billboard quad renderer
  # supporting sprite-sheet UV regions, horizontal/vertical flips, in-plane Z rotation,
  # hardware `TEST_1` alpha-cutout silhouettes, nearest/bilinear texture sampling,
  # and a zero-allocation back-to-front depth-sorted translucent sprite queue.
  module Billboard3D
    enum BillboardMode : UInt8
      FixedWall = 0 # World-oriented quad using explicit right/up vectors
      FullView  = 1 # Full camera-plane billboard (faces camera pitch & yaw)
      YLocked   = 2 # Cylindrical Y-axis billboard (upright world +Y, rotates horizontally to face camera XZ)
    end

    MAX_SORTED_QUADS = 256
    QUAD_STRIDE_F32  =  16 # pos(3), width, height, u0, v0, u1, v1, z_rot, dist_sq, pad(5)
    QUAD_STRIDE_I32  =   8 # tex_handle, packed_rgba, mode, flags(bit0=flip_h, bit1=flip_v, bit2=nearest, bit3=additive), order_idx, pad(3)

    @@queue_inited : Bool = false
    @@queue_count : Int32 = 0
    @@queue_f32 : Pointer(Float32) = Pointer(Float32).null
    @@queue_i32 : Pointer(Int32) = Pointer(Int32).null
    @@sort_order : Pointer(Int32) = Pointer(Int32).null

    private def self.ensure_queue!
      return if @@queue_inited
      @@queue_f32 = Pointer(Float32).malloc(MAX_SORTED_QUADS * QUAD_STRIDE_F32)
      @@queue_i32 = Pointer(Int32).malloc(MAX_SORTED_QUADS * QUAD_STRIDE_I32)
      @@sort_order = Pointer(Int32).malloc(MAX_SORTED_QUADS)
      @@queue_count = 0
      @@queue_inited = true
    end

    struct CameraBasis
      property right : Vector3
      property up : Vector3
      property forward : Vector3

      def initialize(@right : Vector3, @up : Vector3, @forward : Vector3)
      end
    end

    # Computes camera basis vectors `(right, up, forward)` matching `BeginMode3D`.
    def self.camera_basis(cam : Camera3D) : CameraBasis
      fx = cam.target.x - cam.position.x
      fy = cam.target.y - cam.position.y
      fz = cam.target.z - cam.position.z
      flen = Math.sqrt(fx * fx + fy * fy + fz * fz).to_f32
      if flen > 0.0001_f32
        fx /= flen
        fy /= flen
        fz /= flen
      else
        fx = 0.0_f32
        fy = 0.0_f32
        fz = -1.0_f32
      end

      # right = normalize(cross(forward, cam.up))
      rx = fy * cam.up.z - fz * cam.up.y
      ry = fz * cam.up.x - fx * cam.up.z
      rz = fx * cam.up.y - fy * cam.up.x
      rlen = Math.sqrt(rx * rx + ry * ry + rz * rz).to_f32
      if rlen > 0.0001_f32
        rx /= rlen
        ry /= rlen
        rz /= rlen
      else
        rx = 1.0_f32
        ry = 0.0_f32
        rz = 0.0_f32
      end

      # up = cross(right, forward)
      ux = ry * fz - rz * fy
      uy = rz * fx - rx * fz
      uz = rx * fy - ry * fx

      CameraBasis.new(Vector3.new(rx, ry, rz), Vector3.new(ux, uy, uz), Vector3.new(fx, fy, fz))
    end

    # Immediately renders a 3D billboard or Y-billboard quad in the active `Draw3D` pass.
    def self.draw(
      cam : Camera3D,
      tex : Texture,
      pos : Vector3,
      width : Number,
      height : Number,
      mode : BillboardMode = BillboardMode::YLocked,
      tint : Color = Color::White,
      u0 : Float32 = 0.0_f32,
      v0 : Float32 = 0.0_f32,
      u1 : Float32 = 1.0_f32,
      v1 : Float32 = 1.0_f32,
      flip_h : Bool = false,
      flip_v : Bool = false,
      z_rotation : Float32 = 0.0_f32,
      wall_yaw : Float32 = 0.0_f32,
      alpha_cutout : Bool = true,
      nearest_filter : Bool = true,
      blend_mode : Int32 = GL::BLEND_NONE,
      depth_write : Bool = true,
    ) : Nil
      return if tex.handle == 0_u32

      rx = 1.0_f32
      ry = 0.0_f32
      rz = 0.0_f32
      ux = 0.0_f32
      uy = 1.0_f32
      uz = 0.0_f32

      if mode == BillboardMode::FixedWall
        rx = Math.cos(wall_yaw).to_f32
        ry = 0.0_f32
        rz = -Math.sin(wall_yaw).to_f32
        ux = 0.0_f32
        uy = 1.0_f32
        uz = 0.0_f32
      else
        basis = camera_basis(cam)
        cam_right = basis.right
        cam_up = basis.up
        rx = cam_right.x
        ry = cam_right.y
        rz = cam_right.z
        ux = cam_up.x
        uy = cam_up.y
        uz = cam_up.z

        if mode == BillboardMode::YLocked
          dx = cam.position.x - pos.x
          dz = cam.position.z - pos.z
          dlen = Math.sqrt(dx * dx + dz * dz).to_f32
          if dlen > 0.0001_f32
            # cross(cam_fwd_xz(-dx,0,-dz), world_up(0,1,0)) = (dz, 0, -dx) -> screen-right facing camera
            rx = dz / dlen
            ry = 0.0_f32
            rz = -dx / dlen
          else
            rx = cam_right.x
            ry = 0.0_f32
            rz = cam_right.z
          end
          ux = 0.0_f32
          uy = 1.0_f32
          uz = 0.0_f32
        end
      end

      # Apply optional in-plane 2D Z rotation (e.g. tumbling sprites)
      if z_rotation.abs > 0.0001_f32
        cz = Math.cos(z_rotation).to_f32
        sz = Math.sin(z_rotation).to_f32
        nrx = rx * cz + ux * sz
        nry = ry * cz + uy * sz
        nrz = rz * cz + uz * sz
        nux = ux * cz - rx * sz
        nuy = uy * cz - ry * sz
        nuz = uz * cz - rz * sz
        rx = nrx
        ry = nry
        rz = nrz
        ux = nux
        uy = nuy
        uz = nuz
      end

      hw = width.to_f32 * 0.5_f32
      hh = height.to_f32 * 0.5_f32

      su0 = flip_h ? u1 : u0
      su1 = flip_h ? u0 : u1
      sv0 = flip_v ? v1 : v0
      sv1 = flip_v ? v0 : v1

      # 4 corners: top-left, bottom-left, bottom-right, top-right
      tlx = pos.x - rx * hw + ux * hh
      tly = pos.y - ry * hw + uy * hh
      tlz = pos.z - rz * hw + uz * hh

      blx = pos.x - rx * hw - ux * hh
      bly = pos.y - ry * hw - uy * hh
      blz = pos.z - rz * hw - uz * hh

      brx = pos.x + rx * hw - ux * hh
      bry = pos.y + ry * hw - uy * hh
      brz = pos.z + rz * hw - uz * hh

      trx = pos.x + rx * hw + ux * hh
      try_y = pos.y + ry * hw + uy * hh
      trz = pos.z + rz * hw + uz * hh

      GL.push_matrix
      GL.load_identity
      GL.cull_face(GL::CULL_NONE)
      GL.bind_texture(tex)
      GL.tex_filter(!nearest_filter)
      GL.tex_wrap(true)
      GL.blend_mode(blend_mode)
      GL.depth_mask(depth_write)
      GL.alpha_test(alpha_cutout, 24)

      GL.begin(GL::QUADS)
      GL.color(tint)
      GL.tex_coord(su0, sv0); GL.vertex(tlx, tly, tlz)
      GL.tex_coord(su0, sv1); GL.vertex(blx, bly, blz)
      GL.tex_coord(su1, sv1); GL.vertex(brx, bry, brz)
      GL.tex_coord(su1, sv0); GL.vertex(trx, try_y, trz)
      GL.end

      # Restore clean defaults
      GL.alpha_test(false)
      GL.depth_mask(true)
      GL.blend_mode(GL::BLEND_NONE)
      GL.tex_wrap(false)
      GL.tex_filter(true)
      GL.unbind_texture
      GL.pop_matrix
      nil
    end

    # Helper for sprite-sheet frame indexing (`h_frames` columns x `v_frames` rows, 0-indexed `frame`).
    def self.draw_frame(
      cam : Camera3D,
      tex : Texture,
      pos : Vector3,
      width : Number,
      height : Number,
      h_frames : Int32,
      v_frames : Int32,
      frame : Int32,
      mode : BillboardMode = BillboardMode::YLocked,
      tint : Color = Color::White,
      flip_h : Bool = false,
      flip_v : Bool = false,
      z_rotation : Float32 = 0.0_f32,
      wall_yaw : Float32 = 0.0_f32,
      alpha_cutout : Bool = true,
      nearest_filter : Bool = true,
    ) : Nil
      hf = h_frames > 1 ? h_frames : 1
      vf = v_frames > 1 ? v_frames : 1
      tot = hf * vf
      f = frame % tot
      f += tot if f < 0
      col = f % hf
      row = f // hf
      du = 1.0_f32 / hf.to_f32
      dv = 1.0_f32 / vf.to_f32
      u0 = col.to_f32 * du
      v0 = row.to_f32 * dv
      draw(
        cam, tex, pos, width, height,
        mode: mode,
        tint: tint,
        u0: u0, v0: v0, u1: u0 + du, v1: v0 + dv,
        flip_h: flip_h, flip_v: flip_v,
        z_rotation: z_rotation,
        wall_yaw: wall_yaw,
        alpha_cutout: alpha_cutout,
        nearest_filter: nearest_filter,
        blend_mode: (!alpha_cutout || tint.a < 250_u8) ? GL::BLEND_ALPHA : GL::BLEND_NONE,
        depth_write: alpha_cutout && tint.a >= 250_u8
      )
    end

    # Resets the per-frame translucent billboard queue.
    def self.clear_queue : Nil
      ensure_queue!
      @@queue_count = 0
      nil
    end

    # Enqueues a translucent billboard quad for back-to-front depth-sorted rendering at end of 3D pass.
    def self.enqueue_translucent(
      cam : Camera3D,
      tex : Texture,
      pos : Vector3,
      width : Number,
      height : Number,
      mode : BillboardMode = BillboardMode::YLocked,
      tint : Color = Color::White,
      u0 : Float32 = 0.0_f32,
      v0 : Float32 = 0.0_f32,
      u1 : Float32 = 1.0_f32,
      v1 : Float32 = 1.0_f32,
      flip_h : Bool = false,
      flip_v : Bool = false,
      z_rotation : Float32 = 0.0_f32,
      nearest_filter : Bool = true,
      additive : Bool = false,
    ) : Nil
      return if tex.handle == 0_u32 || tint.a == 0_u8
      ensure_queue!
      return if @@queue_count >= MAX_SORTED_QUADS

      idx = @@queue_count
      fb = idx * QUAD_STRIDE_F32
      ib = idx * QUAD_STRIDE_I32

      dx = pos.x - cam.position.x
      dy = pos.y - cam.position.y
      dz = pos.z - cam.position.z

      @@queue_f32[fb + 0] = pos.x
      @@queue_f32[fb + 1] = pos.y
      @@queue_f32[fb + 2] = pos.z
      @@queue_f32[fb + 3] = width.to_f32
      @@queue_f32[fb + 4] = height.to_f32
      @@queue_f32[fb + 5] = u0
      @@queue_f32[fb + 6] = v0
      @@queue_f32[fb + 7] = u1
      @@queue_f32[fb + 8] = v1
      @@queue_f32[fb + 9] = z_rotation
      @@queue_f32[fb + 10] = dx * dx + dy * dy + dz * dz

      packed_col = tint.r.to_i32 | (tint.g.to_i32 << 8) | (tint.b.to_i32 << 16) | (tint.a.to_i32 << 24)
      flags = 0
      flags |= 1 if flip_h
      flags |= 2 if flip_v
      flags |= 4 if nearest_filter
      flags |= 8 if additive

      @@queue_i32[ib + 0] = tex.handle.to_i32
      @@queue_i32[ib + 1] = packed_col
      @@queue_i32[ib + 2] = mode.value.to_i32
      @@queue_i32[ib + 3] = flags

      @@sort_order[idx] = idx
      @@queue_count = idx + 1
      nil
    end

    # Sorts all enqueued translucent billboards back-to-front (descending distance) and flushes them with `ZMSK=1`.
    def self.flush_translucent(cam : Camera3D) : Nil
      return if !@@queue_inited || @@queue_count <= 0
      n = @@queue_count

      # Insertion sort on `@@sort_order` (zero allocations, fast for N <= 256)
      i = 1
      while i < n
        key = @@sort_order[i]
        key_dist = @@queue_f32[key * QUAD_STRIDE_F32 + 10]
        j = i - 1
        while j >= 0 && @@queue_f32[@@sort_order[j] * QUAD_STRIDE_F32 + 10] < key_dist
          @@sort_order[j + 1] = @@sort_order[j]
          j -= 1
        end
        @@sort_order[j + 1] = key
        i += 1
      end

      k = 0
      while k < n
        slot = @@sort_order[k]
        fb = slot * QUAD_STRIDE_F32
        ib = slot * QUAD_STRIDE_I32

        thandle = @@queue_i32[ib + 0].to_u32
        pcol = @@queue_i32[ib + 1]
        mval = @@queue_i32[ib + 2]
        flags = @@queue_i32[ib + 3]

        col = Color.new(
          (pcol & 0xFF).to_u8,
          ((pcol >> 8) & 0xFF).to_u8,
          ((pcol >> 16) & 0xFF).to_u8,
          ((pcol >> 24) & 0xFF).to_u8
        )
        mode = mval == 1 ? BillboardMode::FullView : (mval == 0 ? BillboardMode::FixedWall : BillboardMode::YLocked)
        tex = Texture.new(thandle, 0, 0)

        draw(
          cam,
          tex,
          Vector3.new(@@queue_f32[fb + 0], @@queue_f32[fb + 1], @@queue_f32[fb + 2]),
          @@queue_f32[fb + 3],
          @@queue_f32[fb + 4],
          mode: mode,
          tint: col,
          u0: @@queue_f32[fb + 5],
          v0: @@queue_f32[fb + 6],
          u1: @@queue_f32[fb + 7],
          v1: @@queue_f32[fb + 8],
          flip_h: (flags & 1) != 0,
          flip_v: (flags & 2) != 0,
          z_rotation: @@queue_f32[fb + 9],
          alpha_cutout: false,
          nearest_filter: (flags & 4) != 0,
          blend_mode: (flags & 8) != 0 ? GL::BLEND_ADD : GL::BLEND_ALPHA,
          depth_write: false
        )
        k += 1
      end

      @@queue_count = 0
      nil
    end
  end
end
