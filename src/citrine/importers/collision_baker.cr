module Citrine
  module Importers
    # Generic 3D collision & trigger volume binary serializer (`CCOL` v1).
    # Produces compact 4-byte aligned `.ccol` collision worlds loadable directly into atomic EE memory
    # by `Citrine::Collision3D::World` with zero per-shape heap allocations.
    module CollisionBaker
      MAGIC   = "CCOL"
      VERSION = 1_u16

      enum ShapeKind : UInt8
        AABB      = 0
        OBBY      = 1
        CylinderY = 2
        Sphere    = 3
      end

      FLAG_TRIGGER = 0x01_u8
      FLAG_ENABLED = 0x02_u8

      record ColliderSpec,
        kind : ShapeKind,
        is_trigger : Bool = false,
        enabled : Bool = true,
        user_id : UInt16 = 0_u16,
        layer : UInt16 = 1_u16,
        mask : UInt16 = 0xFFFF_u16,
        cx : Float32 = 0.0_f32,
        cy : Float32 = 0.0_f32,
        cz : Float32 = 0.0_f32,
        ex : Float32 = 0.5_f32,
        ey : Float32 = 0.5_f32,
        ez : Float32 = 0.5_f32,
        yaw_rad : Float32 = 0.0_f32,
        name : String = "",
        param : Float32 = 0.0_f32

      record TriSpec,
        x0 : Float32, y0 : Float32, z0 : Float32,
        x1 : Float32, y1 : Float32, z1 : Float32,
        x2 : Float32, y2 : Float32, z2 : Float32,
        layer : UInt16 = 1_u16,
        mask : UInt16 = 0xFFFF_u16

      def self.hash_name(name : String) : UInt32
        h = 0x811C9DC5_u32
        name.each_byte do |b|
          h = (h ^ b.to_u32) &* 0x01000193_u32
        end
        h
      end

      def self.encode(
        colliders : Array(ColliderSpec),
        triangles : Array(TriSpec) = [] of TriSpec,
      ) : Bytes
        c_cnt = ::Math.min(colliders.size, 65535)
        t_cnt = ::Math.min(triangles.size, 65535)
        tri_off = (16 + c_cnt * 48).to_u32

        io = IO::Memory.new(tri_off.to_i + t_cnt * 40)
        io.write(MAGIC.to_slice)
        io.write_bytes(VERSION, IO::ByteFormat::LittleEndian)
        io.write_bytes(c_cnt.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(t_cnt.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(0_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(tri_off, IO::ByteFormat::LittleEndian)

        c_cnt.times do |i|
          c = colliders[i]
          flags = 0_u8
          flags |= FLAG_TRIGGER if c.is_trigger
          flags |= FLAG_ENABLED if c.enabled
          cos_y = ::Math.cos(c.yaw_rad.to_f64).to_f32
          sin_y = ::Math.sin(c.yaw_rad.to_f64).to_f32

          io.write_byte(c.kind.value)
          io.write_byte(flags)
          io.write_bytes(c.user_id, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.layer, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.mask, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.cx, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.cy, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.cz, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.ex, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.ey, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.ez, IO::ByteFormat::LittleEndian)
          io.write_bytes(cos_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(sin_y, IO::ByteFormat::LittleEndian)
          io.write_bytes(hash_name(c.name), IO::ByteFormat::LittleEndian)
          io.write_bytes(c.param, IO::ByteFormat::LittleEndian)
        end

        t_cnt.times do |i|
          t = triangles[i]
          io.write_bytes(t.x0, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.y0, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.z0, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.x1, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.y1, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.z1, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.x2, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.y2, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.z2, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.layer, IO::ByteFormat::LittleEndian)
          io.write_bytes(t.mask, IO::ByteFormat::LittleEndian)
        end

        io.to_slice
      end
    end
  end
end
