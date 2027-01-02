require "compiler/crystal/syntax"
require "./opcode"
require "./bytecode_compiler/types"

module Citrine
  # Memoized built-in Crystal AST prelude templates (`Exception`, `BitArray`, `Set(T)`, `Deque(T)`,
  # `FileStream`, `Texture`, `Sound`, `Font`, `VideoStream`, `Vector3`, `Camera3D`, `Rect`),
  # injected on demand and pruned if unreachable.
  module StdlibPrelude
    @@exception_def : Crystal::ClassDef? = nil
    @@division_by_zero_def : Crystal::ClassDef? = nil
    @@bit_array_def : Crystal::ClassDef? = nil
    @@set_def : Crystal::ClassDef? = nil
    @@deque_def : Crystal::ClassDef? = nil
    @@file_stream_def : Crystal::ClassDef? = nil
    @@vector3_def : Crystal::ClassDef? = nil
    @@camera3d_def : Crystal::ClassDef? = nil
    @@rect_def : Crystal::ClassDef? = nil
    @@texture_def : Crystal::ClassDef? = nil
    @@sprite_sheet_def : Crystal::ClassDef? = nil
    @@random_def : Crystal::ClassDef? = nil
    @@sound_def : Crystal::ClassDef? = nil
    @@music_def : Crystal::ClassDef? = nil
    @@font_def : Crystal::ClassDef? = nil
    @@video_stream_def : Crystal::ClassDef? = nil

    private def self.parse_class_def(src : String) : Crystal::ClassDef
      ast = Crystal::Parser.parse(src)
      return ast if ast.is_a?(Crystal::ClassDef)
      if ast.is_a?(Crystal::Expressions) && ast.expressions.first?.is_a?(Crystal::ClassDef)
        return ast.expressions.first.as(Crystal::ClassDef)
      end
      raise "Failed to parse stdlib ClassDef"
    end

    def self.exception_def : Crystal::ClassDef
      (@@exception_def ||= parse_class_def(<<-'CR'
        class Exception
          property message : String
          def initialize(@message : String = "")
          end
          def to_s : String
            @message
          end
        end
      CR
      )).clone
    end

    def self.division_by_zero_def : Crystal::ClassDef
      (@@division_by_zero_def ||= parse_class_def(<<-'CR'
        class DivisionByZeroError < Exception
          def initialize(@message : String = "Division by zero")
          end
        end
      CR
      )).clone
    end

    def self.bit_array_def : Crystal::ClassDef
      (@@bit_array_def ||= parse_class_def(<<-'CR'
        class BitArray
          getter size : Int32
          @words : Pointer(UInt32)
          @word_count : Int32

          def initialize(@size : Int32, initial : Bool = false)
            wc = (@size + 31) // 32
            wc = 1 if wc < 1
            @word_count = wc
            @words = Pointer(UInt32).malloc(wc)
            fill(initial)
          end

          def [](idx : Int32) : Bool
            raise "Index out of bounds" if idx < 0 || idx >= @size
            w = @words[idx >> 5]
            ((w >> (idx & 31)) & 1) != 0
          end

          def []=(idx : Int32, val : Bool) : Bool
            raise "Index out of bounds" if idx < 0 || idx >= @size
            wi = idx >> 5
            mask = 1 << (idx & 31)
            if val
              @words[wi] = @words[wi] | mask
            else
              @words[wi] = @words[wi] & (~mask)
            end
            val
          end

          def toggle(idx : Int32) : Nil
            raise "Index out of bounds" if idx < 0 || idx >= @size
            wi = idx >> 5
            @words[wi] = @words[wi] ^ (1 << (idx & 31))
          end

          def fill(val : Bool) : Nil
            pat = val ? -1 : 0
            i = 0
            while i < @word_count
              @words[i] = pat
              i += 1
            end
          end

          def clear : Nil
            fill(false)
          end

          def count(val : Bool = true) : Int32
            total = 0
            i = 0
            while i < @size
              if self[i] == val
                total += 1
              end
              i += 1
            end
            total
          end

          def each(&block : Bool -> Nil)
            i = 0
            while i < @size
              yield self[i]
              i += 1
            end
          end
        end
      CR
      )).clone
    end

    def self.set_def : Crystal::ClassDef
      (@@set_def ||= parse_class_def(<<-'CR'
        class Set(T)
          @map : Hash(T, Bool)

          def initialize(initial_capacity : Int32 = 16)
            @map = Hash(T, Bool).new
          end

          def add(val : T) : Set(T)
            @map[val] = true
            self
          end

          def <<(val : T) : Set(T)
            @map[val] = true
            self
          end

          def includes?(val : T) : Bool
            @map.has_key?(val)
          end

          def delete(val : T) : Bool
            if @map.has_key?(val)
              @map.delete(val)
              true
            else
              false
            end
          end

          def size : Int32
            @map.size
          end

          def empty? : Bool
            @map.size == 0
          end

          def clear : Set(T)
            @map.clear
            self
          end

          def to_a : Array(T)
            @map.keys
          end

          def each(&block : T -> Nil)
            ks = @map.keys
            i = 0
            while i < ks.size
              yield ks[i]
              i += 1
            end
          end

          def |(other : Set(T)) : Set(T)
            out = Set(T).new
            ks1 = @map.keys
            i = 0
            while i < ks1.size
              out.add(ks1[i])
              i += 1
            end
            ks2 = other.to_a
            j = 0
            while j < ks2.size
              out.add(ks2[j])
              j += 1
            end
            out
          end

          def &(other : Set(T)) : Set(T)
            out = Set(T).new
            ks1 = @map.keys
            i = 0
            while i < ks1.size
              k = ks1[i]
              if other.includes?(k)
                out.add(k)
              end
              i += 1
            end
            out
          end

          def -(other : Set(T)) : Set(T)
            out = Set(T).new
            ks1 = @map.keys
            i = 0
            while i < ks1.size
              k = ks1[i]
              unless other.includes?(k)
                out.add(k)
              end
              i += 1
            end
            out
          end
        end
      CR
      )).clone
    end

    def self.deque_def : Crystal::ClassDef
      (@@deque_def ||= parse_class_def(<<-'CR'
        class Deque(T)
          @items : Array(T)
          getter size : Int32

          def initialize(initial_capacity : Int32 = 8)
            @items = Array(T).new(initial_capacity)
            @size = 0
          end

          def push(val : T) : Deque(T)
            @items << val
            @size = @items.size
            self
          end

          def push_back(val : T) : Deque(T)
            push(val)
          end

          def <<(val : T) : Deque(T)
            push(val)
          end

          def pop : T
            raise "Empty deque" if @items.size == 0
            v = @items.pop
            @size = @items.size
            v
          end

          def pop_back : T
            pop
          end

          def unshift(val : T) : Deque(T)
            n = @items.size
            out = Array(T).new(n + 1)
            out << val
            i = 0
            while i < n
              out << @items[i]
              i += 1
            end
            @items = out
            @size = @items.size
            self
          end

          def push_front(val : T) : Deque(T)
            unshift(val)
          end

          def shift : T
            n = @items.size
            raise "Empty deque" if n == 0
            first_v = @items[0]
            @items.delete_at(0)
            @size = @items.size
            first_v
          end

          def pop_front : T
            shift
          end

          def first : T
            raise "Empty deque" if @items.size == 0
            @items[0]
          end

          def last : T
            n = @items.size
            raise "Empty deque" if n == 0
            @items[n - 1]
          end

          def [](idx : Int32) : T
            eff = idx < 0 ? (@items.size + idx) : idx
            raise "Index out of bounds" if eff < 0 || eff >= @items.size
            @items[eff]
          end

          def []=(idx : Int32, val : T) : T
            eff = idx < 0 ? (@items.size + idx) : idx
            raise "Index out of bounds" if eff < 0 || eff >= @items.size
            @items[eff] = val
            val
          end

          def empty? : Bool
            @items.size == 0
          end

          def clear : Deque(T)
            @items.clear
            @size = 0
            self
          end

          def rotate!(n : Int32 = 1) : Deque(T)
            len = @items.size
            return self if len <= 1
            steps = n % len
            steps += len if steps < 0
            k = 0
            while k < steps
              push(shift)
              k += 1
            end
            self
          end

          def to_a : Array(T)
            out = Array(T).new(@items.size)
            i = 0
            while i < @items.size
              out << @items[i]
              i += 1
            end
            out
          end

          def each(&block : T -> Nil)
            i = 0
            while i < @items.size
              yield @items[i]
              i += 1
            end
          end
        end
      CR
      )).clone
    end

    def self.file_stream_def : Crystal::ClassDef
      (@@file_stream_def ||= parse_class_def(<<-'CR'
        class FileStream
          getter path : String
          getter pos : Int32
          getter size : Int32
          @closed : Bool
          @scratch : Bytes
          @rbuf : Bytes
          @rbuf_start : Int32
          @rbuf_len : Int32

          def initialize(@path : String, mode : String = "rb")
            @pos = 0
            sz = File.size(@path)
            raise "File not found" if sz < 0
            @size = sz
            @closed = false
            @scratch = Bytes.new(16)
            @rbuf = Bytes.new(4096)
            @rbuf_start = -1
            @rbuf_len = 0
          end

          def read_slice(buf : Bytes, count : Int32) : Int32
            return 0 if @closed || count <= 0 || @pos >= @size
            lim = count < buf.size ? count : buf.size
            rem = @size - @pos
            lim = rem if rem < lim
            return 0 if lim <= 0

            if lim <= 1024
              if @rbuf_start < 0 || @pos < @rbuf_start || (@pos + lim) > (@rbuf_start + @rbuf_len)
                got = File.read_at(@path, @pos, @rbuf, 4096)
                return 0 if got <= 0
                @rbuf_start = @pos
                @rbuf_len = got
              end
              avail = (@rbuf_start + @rbuf_len) - @pos
              take = lim < avail ? lim : avail
              return 0 if take <= 0
              off = @pos - @rbuf_start
              src_p = @rbuf.to_unsafe
              dst_p = buf.to_unsafe
              k = 0
              while k < take
                dst_p[k] = src_p[off + k]
                k += 1
              end
              @pos += take
              take
            else
              n = File.read_at(@path, @pos, buf, lim)
              if n > 0
                @pos += n
              end
              n < 0 ? 0 : n
            end
          end

          def read(buf : Bytes) : Int32
            read_slice(buf, buf.size)
          end

          def read_bytes(buf : Bytes) : Int32
            read_slice(buf, buf.size)
          end

          def seek(offset : Int32, whence : Int32 = 0) : Int32
            target = if whence == 1
                       @pos + offset
                     elsif whence == 2
                       @size + offset
                     else
                       offset
                     end
            target = 0 if target < 0
            target = @size if target > @size
            @pos = target
            @pos
          end

          def rewind : Int32
            seek(0, 0)
          end

          def tell : Int32
            @pos
          end

          def eof? : Bool
            @pos >= @size
          end

          def closed? : Bool
            @closed
          end

          def close : Nil
            @closed = true
            nil
          end

          def read_u8 : Int32
            n = read_slice(@scratch, 1)
            raise "Unexpected EOF" if n < 1
            @scratch[0]
          end

          def read_byte : Int32
            eof? ? -1 : read_u8
          end

          def read_u16 : Int32
            n = read_slice(@scratch, 2)
            raise "Unexpected EOF" if n < 2
            @scratch[0] | (@scratch[1] << 8)
          end

          def read_i16 : Int32
            v = read_u16
            v >= 32768 ? (v - 65536) : v
          end

          def read_i32 : Int32
            n = read_slice(@scratch, 4)
            raise "Unexpected EOF" if n < 4
            @scratch[0] | (@scratch[1] << 8) | (@scratch[2] << 16) | (@scratch[3] << 24)
          end

          def read_u32 : Int32
            read_i32
          end

          def read_u16_be : Int32
            n = read_slice(@scratch, 2)
            raise "Unexpected EOF" if n < 2
            (@scratch[0] << 8) | @scratch[1]
          end

          def read_i32_be : Int32
            n = read_slice(@scratch, 4)
            raise "Unexpected EOF" if n < 4
            (@scratch[0] << 24) | (@scratch[1] << 16) | (@scratch[2] << 8) | @scratch[3]
          end

          def read_f32 : Float32
            Float32.from_bits(read_i32)
          end

          def read_string(len : Int32) : String
            return "" if len <= 0
            tmp = Bytes.new(len + 1)
            got = read_slice(tmp, len)
            tmp[got] = 0_u8
            String.new(tmp.to_unsafe, got)
          end
        end
      CR
      )).clone
    end

    def self.vector3_def : Crystal::ClassDef
      (@@vector3_def ||= parse_class_def(<<-'CR'
        struct Vector3
          property x : Float32
          property y : Float32
          property z : Float32

          def initialize(x : Float32, y : Float32, z : Float32)
            @x = x.to_f32
            @y = y.to_f32
            @z = z.to_f32
          end

          def self.zero : Vector3
            Vector3.new(0.0_f32, 0.0_f32, 0.0_f32)
          end

          def self.one : Vector3
            Vector3.new(1.0_f32, 1.0_f32, 1.0_f32)
          end

          def self.up : Vector3
            Vector3.new(0.0_f32, 1.0_f32, 0.0_f32)
          end

          def self.down : Vector3
            Vector3.new(0.0_f32, -1.0_f32, 0.0_f32)
          end

          def self.right : Vector3
            Vector3.new(1.0_f32, 0.0_f32, 0.0_f32)
          end

          def self.left : Vector3
            Vector3.new(-1.0_f32, 0.0_f32, 0.0_f32)
          end

          def self.forward : Vector3
            Vector3.new(0.0_f32, 0.0_f32, -1.0_f32)
          end

          def self.back : Vector3
            Vector3.new(0.0_f32, 0.0_f32, 1.0_f32)
          end

          def +(other : Vector3) : Vector3
            Vector3.new(@x + other.x, @y + other.y, @z + other.z)
          end

          def -(other : Vector3) : Vector3
            Vector3.new(@x - other.x, @y - other.y, @z - other.z)
          end

          def *(scalar : Float32) : Vector3
            Vector3.new(@x * scalar.to_f32, @y * scalar.to_f32, @z * scalar.to_f32)
          end

          def /(scalar : Float32) : Vector3
            s = scalar.to_f32
            Vector3.new(@x / s, @y / s, @z / s)
          end

          def dot(other : Vector3) : Float32
            @x * other.x + @y * other.y + @z * other.z
          end

          def cross(other : Vector3) : Vector3
            Vector3.new(
              @y * other.z - @z * other.y,
              @z * other.x - @x * other.z,
              @x * other.y - @y * other.x
            )
          end

          def length_squared : Float32
            @x * @x + @y * @y + @z * @z
          end

          def length : Float32
            Math.sqrt(@x * @x + @y * @y + @z * @z).to_f32
          end
        end
      CR
      )).clone
    end

    def self.camera3d_def : Crystal::ClassDef
      (@@camera3d_def ||= parse_class_def(<<-'CR'
        struct Camera3D
          property position : Vector3
          property target : Vector3
          property up : Vector3
          property fovy : Float32
          property projection : Int32

          def initialize(
            @position : Vector3,
            @target : Vector3,
            @up : Vector3 = Vector3.new(0.0_f32, 1.0_f32, 0.0_f32),
            @fovy : Float32 = 45.0_f32,
            @projection : Int32 = 0
          )
          end
        end
      CR
      )).clone
    end

    def self.rect_def : Crystal::ClassDef
      (@@rect_def ||= parse_class_def(<<-'CR'
        struct Rect
          property x : Float32
          property y : Float32
          property width : Float32
          property height : Float32

          def initialize(x : Float32, y : Float32, width : Float32, height : Float32)
            @x = x.to_f32
            @y = y.to_f32
            @width = width.to_f32
            @height = height.to_f32
          end

          def contains?(px : Float32, py : Float32) : Bool
            fx = px.to_f32
            fy = py.to_f32
            fx >= @x && fx <= (@x + @width) && fy >= @y && fy <= (@y + @height)
          end
        end
      CR
      )).clone
    end

    def self.texture_def : Crystal::ClassDef
      (@@texture_def ||= parse_class_def(<<-'CR'
        struct Texture
          getter handle : Int32
          getter width : Int32
          getter height : Int32

          def initialize(@handle : Int32, @width : Int32 = 64, @height : Int32 = 64)
          end

          def self.load(path : String) : Texture
            h = Citrine.load_texture(path)
            if h == 0
              if path.ends_with?(".png") || path.ends_with?(".bmp") || path.ends_with?(".jpg")
                alt = path[0, path.size - 4] + ".cbt"
                h = Citrine.load_texture(alt)
              elsif path.ends_with?(".jpeg")
                alt = path[0, path.size - 5] + ".cbt"
                h = Citrine.load_texture(alt)
              end
            end
            w = h > 0 ? Citrine.texture_query(h, 1) : 0
            ht = h > 0 ? Citrine.texture_query(h, 2) : 0
            Texture.new(h, w, ht)
          end

          def self.vram_free_blocks : Int32
            Citrine.texture_query(0, 7)
          end

          def self.create_rgba32(width : Int32, height : Int32, pixels, bilinear : Bool = false) : Texture
            h = Citrine.upload_texture_raw(width, height, 0, pixels, Pointer(UInt8).null, bilinear ? 1 : 0)
            w = h > 0 ? Citrine.texture_query(h, 1) : 0
            ht = h > 0 ? Citrine.texture_query(h, 2) : 0
            Texture.new(h, w, ht)
          end

          def self.create_psmt8(width : Int32, height : Int32, pixels, swizzled_clut, bilinear : Bool = false) : Texture
            h = Citrine.upload_texture_raw(width, height, 0x13, pixels, swizzled_clut, bilinear ? 1 : 2)
            w = h > 0 ? Citrine.texture_query(h, 1) : 0
            ht = h > 0 ? Citrine.texture_query(h, 2) : 0
            Texture.new(h, w, ht)
          end

          def update_raw(pixels, swizzled_clut = Pointer(UInt8).null) : Bool
            return false if @handle <= 0
            Citrine.update_texture_raw(@handle, pixels, swizzled_clut) != 0
          end

          def valid? : Bool
            @handle > 0 && Citrine.texture_query(@handle, 0) != 0
          end

          def tbp0 : Int32
            Citrine.texture_query(@handle, 3)
          end

          def cbp : Int32
            Citrine.texture_query(@handle, 4)
          end

          def psm : Int32
            Citrine.texture_query(@handle, 5)
          end

          def draw(
            x, y,
            width = nil, height = nil,
            rotation = 0.0_f32,
            origin = nil,
            scale = 1.0_f32,
            scale_y = nil,
            tint : Color = Color::White,
            flip_x : Bool = false,
            flip_y : Bool = false,
            src : Rect? = nil,
            dest : Rect? = nil
          ) : Nil
            return nil if @handle <= 0
            sx = 0.0_f32
            sy = 0.0_f32
            sw = @width.to_f32
            sh = @height.to_f32
            if s = src
              sx = s.x
              sy = s.y
              sw = s.width
              sh = s.height
            end

            base_w = width ? width.to_f32 : sw
            base_h = height ? height.to_f32 : sh
            sc_x = scale.to_f32
            sc_y = scale_y ? scale_y.to_f32 : sc_x
            fw = base_w * sc_x
            fh = base_h * sc_y
            dx = x.to_f32
            dy = y.to_f32
            if d = dest
              dx = d.x
              dy = d.y
              fw = d.width * sc_x
              fh = d.height * sc_y
            end

            ox = 0.0_f32
            oy = 0.0_f32
            rot = rotation.to_f32
            if !flip_x && !flip_y && rot == 0.0_f32 && fw == sw && fh == sh
              Citrine.draw_texture_rec(@handle, sx, sy, sw, sh, dx - ox, dy - oy, tint)
              return nil
            end

            flip_flags = 0
            flip_flags = flip_flags | 1 if flip_x
            flip_flags = flip_flags | 2 if flip_y
            Citrine.draw_texture_pro(
              @handle,
              sx, sy, sw, sh,
              dx, dy, fw, fh,
              rot, ox, oy,
              tint, flip_flags
            )
            nil
          end

          def sheet(cols : Int32, rows : Int32 = 1) : SpriteSheet
            SpriteSheet.new(self, cols, rows)
          end

          def unload : Nil
            Citrine.unload_texture(@handle) if @handle > 0
            nil
          end
        end
      CR
      )).clone
    end

    def self.sprite_sheet_def : Crystal::ClassDef
      (@@sprite_sheet_def ||= parse_class_def(<<-'CR'
        struct SpriteSheet
          getter texture : Texture
          getter cols : Int32
          getter rows : Int32
          getter cell_width : Int32
          getter cell_height : Int32
          getter frame_count : Int32

          def initialize(@texture : Texture, cols : Int32 = 1, rows : Int32 = 1)
            c = cols > 0 ? cols : 1
            r = rows > 0 ? rows : 1
            @cols = c
            @rows = r
            @cell_width = @texture.width > 0 ? (@texture.width // c) : 0
            @cell_height = @texture.height > 0 ? (@texture.height // r) : 0
            @frame_count = c * r
          end

          def self.load(path : String, cols : Int32 = 1, rows : Int32 = 1) : SpriteSheet
            SpriteSheet.new(Texture.load(path), cols, rows)
          end

          def valid? : Bool
            @texture.valid? && @cell_width > 0 && @cell_height > 0
          end

          def frame_rect(frame : Int32) : Rect
            f = frame
            f = 0 if f < 0
            f = f % @frame_count if @frame_count > 0
            col = f % @cols
            row = f // @cols
            Rect.new(
              (col * @cell_width).to_f32,
              (row * @cell_height).to_f32,
              @cell_width.to_f32,
              @cell_height.to_f32
            )
          end

          def draw(
            frame : Int32,
            x, y,
            width = nil,
            height = nil,
            tint : Color = Color::White,
            flip_x : Bool = false,
            flip_y : Bool = false
          ) : Nil
            return nil if @texture.handle <= 0 || @cell_width <= 0 || @cell_height <= 0
            f = frame
            f = 0 if f < 0
            f = f % @frame_count if @frame_count > 0
            sx = ((f % @cols) * @cell_width).to_f32
            sy = ((f // @cols) * @cell_height).to_f32
            sw = @cell_width.to_f32
            sh = @cell_height.to_f32
            dw = width ? width.to_f32 : sw
            dh = height ? height.to_f32 : sh
            dx = x.to_f32
            dy = y.to_f32
            if !flip_x && !flip_y && dw == sw && dh == sh
              Citrine.draw_texture_rec(@texture.handle, sx, sy, sw, sh, dx, dy, tint)
            else
              flags = (flip_x ? 1 : 0) | (flip_y ? 2 : 0)
              Citrine.draw_texture_pro(@texture.handle, sx, sy, sw, sh, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, tint, flags)
            end
            nil
          end

          def unload : Nil
            @texture.unload
          end
        end
      CR
      )).clone
    end

    def self.random_def : Crystal::ClassDef
      (@@random_def ||= parse_class_def(<<-'CR'
        class Random
          property state : Int32

          def initialize(seed : Int32 = 0)
            s = seed != 0 ? seed : Citrine.rtc_seed(0)
            s = 0x5A17C3E9 if s == 0
            @state = s
          end

          def self.default : Random
            Random.new(0)
          end

          def next_u32 : Int32
            x = @state
            x = 0x5A17C3E9 if x == 0
            x = x ^ (x << 13)
            x = x ^ ((x >> 17) & 0x7FFF)
            x = x ^ (x << 5)
            @state = x
            x
          end

          def next_float : Float32
            (next_u32 & 0x00FFFFFF).to_f32 / 16777216.0_f32
          end

          def next_bool : Bool
            (next_u32 & 1) != 0
          end

          def next_int(min : Int32, max : Int32) : Int32
            return min if max <= min
            span = (max - min) + 1
            min + ((next_u32 & 0x7FFFFFFF) % span)
          end

          def rand : Float32
            next_float
          end

          def rand(max : Int32) : Int32
            return 0 if max <= 1
            (next_u32 & 0x7FFFFFFF) % max
          end

          def rand(min : Float32, max : Float32) : Float32
            min + (max - min) * next_float
          end

          def self.rand : Float32
            ((Citrine.rand & 0x00FFFFFF).to_f32) / 16777216.0_f32
          end

          def self.rand(max : Int32) : Int32
            return 0 if max <= 1
            (Citrine.rand & 0x7FFFFFFF) % max
          end

          def self.next_float : Float32
            ((Citrine.rand & 0x00FFFFFF).to_f32) / 16777216.0_f32
          end
        end
      CR
      )).clone
    end

    def self.sound_def : Crystal::ClassDef
      (@@sound_def ||= parse_class_def(<<-'CR'
        struct Sound
          property handle : Int32
          property path : String

          def initialize(@handle : Int32, @path : String = "")
          end

          def self.load(path : String) : Sound
            eff = path
            h = Citrine.load_sound(eff)
            if h == 0 && (eff.ends_with?(".wav") || eff.ends_with?(".ogg") || eff.ends_with?(".mp3"))
              eff = eff[0, eff.size - 4] + ".vag"
              h = Citrine.load_sound(eff)
            end
            Sound.new(h, eff)
          end

          def valid? : Bool
            @handle > 0
          end

          def duration : Float32
            @handle > 0 ? Citrine.sound_duration(@handle) : 0.0_f32
          end

          def play(vol : Int32 = -1) : Nil
            return nil if @handle <= 0
            Citrine.set_sound_volume(@handle, vol) if vol >= 0
            Citrine.play_sound(@handle)
            nil
          end

          def stop : Nil
            Citrine.stop_sound(@handle) if @handle > 0
            nil
          end

          def volume=(vol : Int32) : Int32
            Citrine.set_sound_volume(@handle, vol) if @handle > 0
            vol
          end

          def set_volume(vol : Int32) : Nil
            Citrine.set_sound_volume(@handle, vol) if @handle > 0
            nil
          end

          def pitch=(mult : Float32) : Float32
            Citrine.set_sound_pitch(@handle, mult) if @handle > 0
            mult
          end

          def unload : Nil
            if @handle > 0
              Citrine.unload_sound(@handle)
              @handle = 0
            end
            nil
          end
        end
      CR
      )).clone
    end

    def self.music_def : Crystal::ClassDef
      (@@music_def ||= parse_class_def(<<-'CR'
        struct Music
          property path : String
          property looping : Bool

          def initialize(@path : String, @looping : Bool = true)
          end

          def self.load(path : String, loop : Bool = true) : Music
            eff = path
            if !File.exists?(eff)
              if eff.ends_with?(".ogg") || eff.ends_with?(".mp3") || eff.ends_with?(".wav")
                eff = eff[0, eff.size - 4] + ".cas"
              elsif eff.ends_with?(".flac") || eff.ends_with?(".opus")
                eff = eff[0, eff.size - 5] + ".cas"
              end
            end
            Music.new(eff, loop)
          end

          def play : Bool
            Citrine.play_stream(@path)
          end

          def pause : Bool
            Citrine.pause_stream
          end

          def resume : Bool
            Citrine.resume_stream
          end

          def stop : Bool
            Citrine.stop_stream
          end

          def playing? : Bool
            Citrine.cdda_status != 0
          end

          def seek(time_sec : Float32) : Bool
            Citrine.seek_stream(time_sec)
          end

          def volume=(vol : Int32) : Int32
            Citrine.set_stream_volume(vol)
            vol
          end

          def unload : Nil
            Citrine.stop_stream
            nil
          end
        end
      CR
      )).clone
    end

    def self.font_def : Crystal::ClassDef
      (@@font_def ||= parse_class_def(<<-'CR'
        class Font
          getter path : String
          getter size : Int32
          getter line_height : Int32
          getter base : Int32
          getter atlas_width : Int32
          getter atlas_height : Int32
          getter glyph_count : Int32
          getter page_count : Int32
          getter tex_handle : Int32
          getter? nearest : Bool
          @table : Pointer(Int32)
          @page_handles : Pointer(Int32)
          @uni_mask : Int32
          @uni_codes : Pointer(Int32)
          @uni_metrics : Pointer(Int32)
          @allocated : Bool

          def self.load(path : String, nearest : Bool = false) : Font
            Font.new(path, nearest)
          end

          def self.default : Font
            Font.new("", true)
          end

          def initialize(raw_path : String, nearest : Bool = false)
            eff = raw_path
            if eff.bytesize > 0 && !File.exists?(eff)
              if eff.ends_with?(".woff")
                eff = eff[0, eff.size - 5] + ".cbf"
              elsif eff.ends_with?(".ttf") || eff.ends_with?(".ttc") || eff.ends_with?(".otf") || eff.ends_with?(".otc") || eff.ends_with?(".fnt") || eff.ends_with?(".bdf") || eff.ends_with?(".hex")
                eff = eff[0, eff.size - 4] + ".cbf"
              end
            end
            @path = eff
            @size = 16
            @line_height = 20
            @base = 13
            @atlas_width = 0
            @atlas_height = 0
            @glyph_count = 0
            @page_count = 0
            @tex_handle = 0
            @nearest = nearest
            @table = Pointer(Int32).malloc(1024, 0)
            @page_handles = Pointer(Int32).malloc(16, 0)
            @uni_mask = 0
            @uni_codes = Pointer(Int32).malloc(4, -1)
            @uni_metrics = Pointer(Int32).malloc(32, 0)
            @allocated = true

            return if @path.bytesize == 0

            hdr = Bytes.new(20)
            got_h = File.read_at(@path, 0, hdr, 20)
            is_cbf1 = got_h >= 16 && hdr[0] == 67_u8 && hdr[1] == 66_u8 && hdr[2] == 70_u8 && hdr[3] == 49_u8
            is_cbf2 = got_h >= 20 && hdr[0] == 67_u8 && hdr[1] == 66_u8 && hdr[2] == 70_u8 && hdr[3] == 50_u8

            if is_cbf1 || is_cbf2
              ver = hdr[4].to_i32 | (hdr[5].to_i32 << 8)
              @size = hdr[6].to_i32 | (hdr[7].to_i32 << 8)
              @size = 16 if @size <= 0
              if (ver >> 8) == 2 && (ver & 0xFF) >= 4
                @line_height = ver & 0xFF
              else
                @line_height = (@size * 6) // 5
              end
              @atlas_width = hdr[8].to_i32 | (hdr[9].to_i32 << 8)
              @atlas_height = hdr[10].to_i32 | (hdr[11].to_i32 << 8)
              @glyph_count = hdr[12].to_i32 | (hdr[13].to_i32 << 8) | (hdr[14].to_i32 << 16) | (hdr[15].to_i32 << 24)
              @page_count = is_cbf2 ? (hdr[16].to_i32 | (hdr[17].to_i32 << 8)) : 1
              @base = is_cbf2 ? (hdr[18].to_i32 | (hdr[19].to_i32 << 8)) : ((@size * 4) // 5)
              @base = (@size * 4) // 5 if @base <= 0
              @page_count = 1 if @page_count <= 0
              @page_count = 16 if @page_count > 16

              if @atlas_width > 0 && @atlas_height > 0 && @glyph_count > 0
                rec_stride = is_cbf2 ? 20 : 30
                hdr_bytes = is_cbf2 ? 20 : 16
                g_bytes = @glyph_count * rec_stride
                pix_offset = hdr_bytes + g_bytes

                # Upload 1..@page_count PSMT8 atlas pages first so glyph records store direct GS tex_handle!
                clut = Bytes.new(1024)
                ci = 0
                while ci < 256
                  dst_i = (ci & ~24) | ((ci & 8) << 1) | ((ci & 16) >> 1)
                  gs_a = ci == 0 ? 0 : ((ci + 1) >> 1)
                  co = dst_i << 2
                  clut[co] = 255_u8
                  clut[co + 1] = 255_u8
                  clut[co + 2] = 255_u8
                  clut[co + 3] = gs_a.to_u8
                  ci += 1
                end

                pix_bytes = @atlas_width * @atlas_height
                pixels = Bytes.new(pix_bytes)
                bilin = nearest ? 2 : 1
                pi = 0
                while pi < @page_count
                  got_p = File.read_at(@path, pix_offset + pi * pix_bytes, pixels, pix_bytes)
                  if got_p >= pix_bytes
                    th = Citrine.upload_texture_raw(@atlas_width, @atlas_height, 0x13, pixels.to_unsafe, clut.to_unsafe, bilin)
                    @page_handles[pi] = th
                    @tex_handle = th if pi == 0
                  end
                  pi += 1
                end
                GC.free(pixels.to_unsafe.as(Void*))
                GC.free(clut.to_unsafe.as(Void*))

                # Allocate O(1) Unicode open-addressing hash table when CBF2 or >128 glyphs
                if is_cbf2 || @glyph_count > 96
                  cap = 256
                  while cap < @glyph_count * 2
                    cap = cap << 1
                  end
                  GC.free(@uni_codes.as(Void*))
                  GC.free(@uni_metrics.as(Void*))
                  @uni_mask = cap - 1
                  @uni_codes = Pointer(Int32).malloc(cap, -1)
                  @uni_metrics = Pointer(Int32).malloc(cap * 8, 0)
                end

                g_buf = Bytes.new(g_bytes)
                got_g = File.read_at(@path, hdr_bytes, g_buf, g_bytes)
                if got_g >= g_bytes
                  fw = @atlas_width.to_f32
                  fh = @atlas_height.to_f32
                  idx = 0
                  while idx < @glyph_count
                    off = idx * rec_stride
                    code = g_buf[off].to_i32 | (g_buf[off + 1].to_i32 << 8) | (g_buf[off + 2].to_i32 << 16) | (g_buf[off + 3].to_i32 << 24)
                    sx = 0
                    sy = 0
                    gw = 0
                    gh = 0
                    xo = 0
                    yo = 0
                    xa = 0
                    pg = 0

                    if is_cbf2
                      sx = g_buf[off + 4].to_i32 | (g_buf[off + 5].to_i32 << 8)
                      sy = g_buf[off + 6].to_i32 | (g_buf[off + 7].to_i32 << 8)
                      gw = g_buf[off + 8].to_i32 | (g_buf[off + 9].to_i32 << 8)
                      gh = g_buf[off + 10].to_i32 | (g_buf[off + 11].to_i32 << 8)
                      xo = g_buf[off + 12].to_i32 | (g_buf[off + 13].to_i32 << 8)
                      xo -= 65536 if xo >= 32768
                      yo = g_buf[off + 14].to_i32 | (g_buf[off + 15].to_i32 << 8)
                      yo -= 65536 if yo >= 32768
                      xa = g_buf[off + 16].to_i32 | (g_buf[off + 17].to_i32 << 8)
                      pg = g_buf[off + 18].to_i32
                    else
                      u0_bits = g_buf[off + 4].to_i32 | (g_buf[off + 5].to_i32 << 8) | (g_buf[off + 6].to_i32 << 16) | (g_buf[off + 7].to_i32 << 24)
                      v0_bits = g_buf[off + 8].to_i32 | (g_buf[off + 9].to_i32 << 8) | (g_buf[off + 10].to_i32 << 16) | (g_buf[off + 11].to_i32 << 24)
                      u0 = Float32.from_bits(u0_bits)
                      v0 = Float32.from_bits(v0_bits)
                      sx = (u0 * fw + 0.5_f32).to_i32
                      sy = (v0 * fh + 0.5_f32).to_i32
                      gw = g_buf[off + 20].to_i32 | (g_buf[off + 21].to_i32 << 8)
                      gh = g_buf[off + 22].to_i32 | (g_buf[off + 23].to_i32 << 8)
                      xo = g_buf[off + 24].to_i32 | (g_buf[off + 25].to_i32 << 8)
                      xo -= 65536 if xo >= 32768
                      yo = g_buf[off + 26].to_i32 | (g_buf[off + 27].to_i32 << 8)
                      yo -= 65536 if yo >= 32768
                      xa = g_buf[off + 28].to_i32 | (g_buf[off + 29].to_i32 << 8)
                    end

                    pg = 0 if pg < 0 || pg >= @page_count
                    p_th = @page_handles[pg]
                    p_th = @tex_handle if p_th <= 0
                    p_th = 1 if p_th <= 0

                    if code >= 0 && code < 128
                      base = code << 3
                      @table[base] = p_th
                      @table[base + 1] = sx
                      @table[base + 2] = sy
                      @table[base + 3] = gw
                      @table[base + 4] = gh
                      @table[base + 5] = xo
                      @table[base + 6] = yo
                      @table[base + 7] = xa
                    elsif code >= 128 && @uni_mask > 0
                      slot = ((code ^ (code >> 16)) * 0x45D9F3B) & @uni_mask
                      probes = 0
                      while probes <= @uni_mask
                        existing = @uni_codes[slot]
                        if existing == -1 || existing == code
                          @uni_codes[slot] = code
                          mb = slot << 3
                          @uni_metrics[mb] = p_th
                          @uni_metrics[mb + 1] = sx
                          @uni_metrics[mb + 2] = sy
                          @uni_metrics[mb + 3] = gw
                          @uni_metrics[mb + 4] = gh
                          @uni_metrics[mb + 5] = xo
                          @uni_metrics[mb + 6] = yo
                          @uni_metrics[mb + 7] = xa
                          break
                        end
                        slot = (slot + 1) & @uni_mask
                        probes += 1
                      end
                    end
                    idx += 1
                  end
                end
                GC.free(g_buf.to_unsafe.as(Void*))
              end
            end
            GC.free(hdr.to_unsafe.as(Void*))
          end

          def valid? : Bool
            @tex_handle > 0 && @glyph_count > 0
          end

          def loaded? : Bool
            @tex_handle > 0 && @glyph_count > 0
          end

          def page_texture_handle(page : Int32 = 0) : Int32
            return @tex_handle if !@allocated || page < 0 || page >= @page_count
            h = @page_handles[page]
            h > 0 ? h : @tex_handle
          end

          def has_glyph?(code : Int32) : Bool
            lookup_exact_glyph_ptr(code).address != 0
          end

          def glyph_metric(code : Int32, field : Int32) : Int32
            return 0 if field < 0 || field >= 8
            ptr = lookup_exact_glyph_ptr(code)
            ptr.address != 0 ? ptr[field] : 0
          end

          def scaled_line_height(target_size : Int32 = @size) : Int32
            return target_size if @size <= 0
            ((@line_height.to_f32 * target_size.to_f32) / @size.to_f32 + 0.5_f32).to_i32
          end

          # Zero-allocation UTF-8 codepoint + byte-length decoder (`(step << 21) | codepoint`).
          private def decode_utf8_packed(text : String, idx : Int32, limit : Int32) : Int32
            b0 = text.byte_at(idx).to_i32
            if b0 < 0x80
              return (1 << 21) | b0
            elsif (b0 & 0xE0) == 0xC0 && idx + 1 < limit
              b1 = text.byte_at(idx + 1).to_i32
              if (b1 & 0xC0) == 0x80
                cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
                return (2 << 21) | cp
              end
            elsif (b0 & 0xF0) == 0xE0 && idx + 2 < limit
              b1 = text.byte_at(idx + 1).to_i32
              b2 = text.byte_at(idx + 2).to_i32
              if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80
                cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
                return (3 << 21) | cp
              end
            elsif (b0 & 0xF8) == 0xF0 && idx + 3 < limit
              b1 = text.byte_at(idx + 1).to_i32
              b2 = text.byte_at(idx + 2).to_i32
              b3 = text.byte_at(idx + 3).to_i32
              if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80
                cp = ((b0 & 0x07) << 18) | ((b1 & 0x3F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F)
                return (4 << 21) | cp
              end
            end
            (1 << 21) | 0xFFFD
          end

          private def zero_width_code?(c : Int32) : Bool
            (c >= 0x0300 && c <= 0x036F) ||
              (c >= 0x1AB0 && c <= 0x1AFF) ||
              (c >= 0x1DC0 && c <= 0x1DFF) ||
              (c >= 0x200B && c <= 0x200F) ||
              (c >= 0x20D0 && c <= 0x20FF) ||
              (c >= 0xFE00 && c <= 0xFE0F) ||
              (c >= 0xFE20 && c <= 0xFE2F) ||
              c == 0xFEFF
          end

          private def lookup_exact_glyph_ptr(code : Int32) : Pointer(Int32)
            if code >= 0 && code < 128
              base = code << 3
              return @table + base if @table[base] != 0
              return Pointer(Int32).null
            end
            if @uni_mask > 0
              slot = ((code ^ (code >> 16)) * 0x45D9F3B) & @uni_mask
              probes = 0
              while probes <= @uni_mask
                existing = @uni_codes[slot]
                if existing == code
                  return @uni_metrics + (slot << 3)
                elsif existing == -1
                  break
                end
                slot = (slot + 1) & @uni_mask
                probes += 1
              end
            end
            Pointer(Int32).null
          end

          # Resolves a pointer to the 8-Int32 metric record `{tex_handle, sx, sy, gw, gh, xo, yo, xa}` for `code`,
          # supporting Unicode spaces, Shift-JIS/Unicode wave-dash/quote/dash aliases, and `U+FFFD` replacement.
          private def find_glyph_ptr(code : Int32) : Pointer(Int32)
            return Pointer(Int32).null if zero_width_code?(code)
            exact = lookup_exact_glyph_ptr(code)
            return exact if exact.address != 0

            # Unicode spaces -> ASCII space (32)
            if code == 0x00A0 || (code >= 0x2000 && code <= 0x200A) || code == 0x202F || code == 0x205F
              sp = lookup_exact_glyph_ptr(32)
              return sp if sp.address != 0
            end

            # Runtime Shift-JIS / Unicode punctuation aliases
            alt = if code == 0x301C
                    0xFF5E
                  elsif code == 0xFF5E
                    0x301C
                  elsif code == 0x2014 || code == 0x2015 || (code >= 0x2010 && code <= 0x2013) || code == 0x2212
                    45
                  elsif (code >= 0x2018 && code <= 0x201B) || code == 0x2032 || code == 0x02BC
                    39
                  elsif (code >= 0x201C && code <= 0x201E) || code == 0x2033
                    34
                  elsif code == 0x2022 || code == 0x00B7 || code == 0x30FB || code == 0x2219
                    46
                  else
                    0
                  end
            if alt > 0
              aptr = lookup_exact_glyph_ptr(alt)
              return aptr if aptr.address != 0
              if alt == 0xFF5E || alt == 0x301C
                tptr = lookup_exact_glyph_ptr(126)
                return tptr if tptr.address != 0
              end
            end

            if @uni_mask > 0 && code != 0xFFFD
              r_ptr = lookup_exact_glyph_ptr(0xFFFD)
              return r_ptr if r_ptr.address != 0
            end
            if @table[63 << 3] != 0
              return @table + (63 << 3)
            end
            Pointer(Int32).null
          end

          def measure_slice(text : String, start_i : Int32, end_i : Int32, target_size : Int32 = @size) : Int32
            return 0 if end_i <= start_i || @size <= 0
            scale = target_size.to_f32 / @size.to_f32
            cur_w = 0.0_f32
            i = start_i
            while i < end_i
              pk = decode_utf8_packed(text, i, end_i)
              step = pk >> 21
              c = pk & 0x1FFFFF
              if c >= 32 && !zero_width_code?(c)
                gptr = find_glyph_ptr(c)
                adv = gptr.address != 0 ? gptr[7] : (c >= 0x3000 ? @size : (@size // 2))
                cur_w += adv.to_f32 * scale
              end
              i += step
            end
            (cur_w + 0.5_f32).to_i32
          end

          def line_count(text : String) : Int32
            n = text.bytesize
            return 0 if n == 0
            cnt = 1
            i = 0
            while i < n
              cnt += 1 if text.byte_at(i) == 10_u8
              i += 1
            end
            cnt
          end

          def measure(text : String, target_size : Int32 = @size) : Int32
            return 0 if text.bytesize == 0 || @size <= 0
            scale = target_size.to_f32 / @size.to_f32
            max_w = 0.0_f32
            cur_w = 0.0_f32
            i = 0
            n = text.bytesize
            while i < n
              pk = decode_utf8_packed(text, i, n)
              step = pk >> 21
              c = pk & 0x1FFFFF
              if c == 10
                max_w = cur_w if cur_w > max_w
                cur_w = 0.0_f32
              elsif c >= 32 && !zero_width_code?(c)
                gptr = find_glyph_ptr(c)
                adv = gptr.address != 0 ? gptr[7] : (c >= 0x3000 ? @size : (@size // 2))
                cur_w += adv.to_f32 * scale
              end
              i += step
            end
            max_w = cur_w if cur_w > max_w
            (max_w + 0.5_f32).to_i32
          end

          def draw(text : String, x : Int32, y : Int32, size : Int32 = @size, color : Color = Color::White) : Nil
            draw_aligned(text, x, y, size, color, 0, 0)
          end

          def draw_centered(
            text : String,
            cx : Int32,
            y : Int32,
            size : Int32 = @size,
            color : Color = Color::White,
            shadow : Bool = false,
            extra_line_gap : Int32 = 0
          ) : Nil
            if shadow && color.a > 0_u8
              sh_a = ((color.a.to_i32 * 3) // 4).to_u8
              draw_aligned(text, cx + 1, y + 1, size, Color.new(0_u8, 0_u8, 0_u8, sh_a), 1, extra_line_gap)
            end
            draw_aligned(text, cx, y, size, color, 1, extra_line_gap)
          end

          def draw_right(
            text : String,
            rx : Int32,
            y : Int32,
            size : Int32 = @size,
            color : Color = Color::White,
            extra_line_gap : Int32 = 0
          ) : Nil
            draw_aligned(text, rx, y, size, color, 2, extra_line_gap)
          end

          # Zero-allocation multi-line aligned UTF-8 glyph renderer (`align`: 0 = left at `x`, 1 = centered on `x`, 2 = right at `x`).
          def draw_aligned(
            text : String,
            x : Int32,
            y : Int32,
            size : Int32 = @size,
            color : Color = Color::White,
            align : Int32 = 0,
            extra_line_gap : Int32 = 0
          ) : Nil
            return if text.bytesize == 0 || color.a == 0_u8
            if @tex_handle <= 0 || @size <= 0
              dx_fb = align == 1 ? (x - (text.bytesize * 6)) : (align == 2 ? (x - text.bytesize * 12) : x)
              Citrine.draw_text(text, dx_fb, y, size, color)
              return nil
            end
            scale = size.to_f32 / @size.to_f32
            line_step = (@line_height.to_f32 * scale + extra_line_gap.to_f32)
            pen_y = y.to_f32
            n = text.bytesize
            line_start = 0

            while line_start <= n
              line_end = line_start
              while line_end < n && text.byte_at(line_end) != 10_u8
                line_end += 1
              end

              if line_end > line_start
                lw = align == 0 ? 0 : measure_slice(text, line_start, line_end, size)
                pen_x = if align == 1
                          (x - lw // 2).to_f32
                        elsif align == 2
                          (x - lw).to_f32
                        else
                          x.to_f32
                        end

                i = line_start
                while i < line_end
                  pk = decode_utf8_packed(text, i, line_end)
                  step = pk >> 21
                  c = pk & 0x1FFFFF
                  if c >= 32 && !zero_width_code?(c)
                    gptr = find_glyph_ptr(c)
                    if gptr.address != 0
                      th = gptr[0]
                      sx = gptr[1]
                      sy = gptr[2]
                      gw = gptr[3]
                      gh = gptr[4]
                      xo = gptr[5]
                      yo = gptr[6]
                      xa = gptr[7]
                      if c != 32 && c != 0x3000 && gw > 0 && gh > 0
                        dx = (pen_x + xo.to_f32 * scale + 0.5_f32).to_i32
                        dy = (pen_y + yo.to_f32 * scale + 0.5_f32).to_i32
                        dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                        dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                        dw = 1 if dw < 1
                        dh = 1 if dh < 1
                        Citrine.draw_texture_pro(th, sx, sy, gw, gh, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, color, 0)
                      end
                      pen_x += xa.to_f32 * scale
                    else
                      pen_x += (c >= 0x3000 ? @size : (@size // 2)).to_f32 * scale
                    end
                  end
                  i += step
                end
              end

              break if line_end >= n
              pen_y += line_step
              line_start = line_end + 1
            end
            nil
          end

          # Draws single-line UTF-8 text horizontally clipped to `[clip_x0, clip_x0 + max_width]`
          # with pixel-exact sub-glyph UV trimming so scrolling/bounded columns never overflow!
          private def draw_horizontal_clipped(
            text : String,
            pen_start_x : Float32,
            y : Int32,
            clip_x0 : Int32,
            clip_x1 : Int32,
            size : Int32,
            color : Color
          ) : Nil
            return if clip_x1 <= clip_x0 || @tex_handle <= 0 || @size <= 0
            scale = size.to_f32 / @size.to_f32
            inv_scale = @size.to_f32 / size.to_f32
            pen_x = pen_start_x
            pen_y = y.to_f32
            n = text.bytesize
            i = 0

            while i < n
              pk = decode_utf8_packed(text, i, n)
              step = pk >> 21
              c = pk & 0x1FFFFF
              break if c == 10
              if c >= 32 && !zero_width_code?(c)
                gptr = find_glyph_ptr(c)
                if gptr.address != 0
                  th = gptr[0]
                  sx = gptr[1]
                  sy = gptr[2]
                  gw = gptr[3]
                  gh = gptr[4]
                  xo = gptr[5]
                  yo = gptr[6]
                  xa = gptr[7]
                  if c != 32 && c != 0x3000 && gw > 0 && gh > 0
                    dx0 = (pen_x + xo.to_f32 * scale + 0.5_f32).to_i32
                    dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                    dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                    dw = 1 if dw < 1
                    dh = 1 if dh < 1
                    dx1 = dx0 + dw

                    if dx1 > clip_x0 && dx0 < clip_x1
                      vis_x0 = dx0 < clip_x0 ? clip_x0 : dx0
                      vis_x1 = dx1 > clip_x1 ? clip_x1 : dx1
                      vis_w = vis_x1 - vis_x0
                      if vis_w > 0
                        trim_l = ((vis_x0 - dx0).to_f32 * inv_scale + 0.5_f32).to_i32
                        src_w = (vis_w.to_f32 * inv_scale + 0.5_f32).to_i32
                        src_w = 1 if src_w < 1
                        src_w = gw - trim_l if trim_l + src_w > gw
                        if src_w > 0
                          dy = (pen_y + yo.to_f32 * scale + 0.5_f32).to_i32
                          Citrine.draw_texture_pro(th, sx + trim_l, sy, src_w, gh, vis_x0, dy, vis_w, dh, 0.0_f32, 0.0_f32, 0.0_f32, color, 0)
                        end
                      end
                    end
                  end
                  pen_x += xa.to_f32 * scale
                  break if pen_x.to_i32 > clip_x1 + 4
                else
                  pen_x += (c >= 0x3000 ? @size : (@size // 2)).to_f32 * scale
                end
              end
              i += step
            end
            nil
          end

          # Draws single-line UTF-8 text bounded inside `[x, x + max_width]` with zero heap allocations.
          def draw_clipped(
            text : String,
            x : Int32,
            y : Int32,
            max_width : Int32,
            size : Int32 = @size,
            color : Color = Color::White
          ) : Nil
            return if text.bytesize == 0 || max_width <= 0 || color.a == 0_u8
            if @tex_handle <= 0 || @size <= 0
              Citrine.draw_text(text, x, y, size, color)
              return nil
            end
            draw_horizontal_clipped(text, x.to_f32, y, x, x + max_width, size, color)
          end

          # Smooth Spotify-style horizontal marquee renderer for bounded columns:
          # renders statically when `measure(text, size) <= max_width`, or smoothly scrolls with end pauses when wider!
          def draw_marquee(
            text : String,
            x : Int32,
            y : Int32,
            max_width : Int32,
            time_sec : Float32,
            size : Int32 = @size,
            color : Color = Color::White,
            speed : Float32 = 30.0_f32
          ) : Nil
            return if text.bytesize == 0 || max_width <= 0 || color.a == 0_u8
            if @tex_handle <= 0 || @size <= 0
              Citrine.draw_text(text, x, y, size, color)
              return nil
            end
            tw = measure(text, size)
            if tw <= max_width
              draw_aligned(text, x, y, size, color, 0, 0)
              return nil
            end

            gap = 40
            cycle_px = (tw + gap).to_f32
            eff_spd = speed > 4.0_f32 ? speed : 30.0_f32
            pause_sec = 1.6_f32
            scroll_dur = cycle_px / eff_spd
            period = pause_sec + scroll_dur
            t = time_sec >= 0.0_f32 ? time_sec : 0.0_f32
            loops = (t / period).floor
            local_t = t - loops * period

            shift = local_t <= pause_sec ? 0.0_f32 : ((local_t - pause_sec) * eff_spd)
            shift = cycle_px if shift > cycle_px

            clip_x1 = x + max_width
            p0 = x.to_f32 - shift
            draw_horizontal_clipped(text, p0, y, x, clip_x1, size, color)
            if p0 + cycle_px < clip_x1.to_f32
              draw_horizontal_clipped(text, p0 + cycle_px, y, x, clip_x1, size, color)
            end
            nil
          end

          # Draws centered text rotated around `(cx, cy)` by `angle_deg` degrees using GS hardware rotated quads.
          def draw_rotated(
            text : String,
            cx : Int32,
            cy : Int32,
            angle_deg : Float32,
            size : Int32 = @size,
            color : Color = Color::White
          ) : Nil
            return if @tex_handle <= 0 || text.bytesize == 0 || @size <= 0 || color.a == 0_u8
            scale = size.to_f32 / @size.to_f32
            line_step = @line_height.to_f32 * scale
            total_lines = line_count(text)
            total_h = total_lines.to_f32 * line_step
            local_y = -total_h * 0.5_f32
            n = text.bytesize
            line_start = 0

            while line_start <= n
              line_end = line_start
              while line_end < n && text.byte_at(line_end) != 10_u8
                line_end += 1
              end

              if line_end > line_start
                lw = measure_slice(text, line_start, line_end, size).to_f32
                local_x = -lw * 0.5_f32
                i = line_start
                while i < line_end
                  pk = decode_utf8_packed(text, i, line_end)
                  step = pk >> 21
                  c = pk & 0x1FFFFF
                  if c >= 32 && !zero_width_code?(c)
                    gptr = find_glyph_ptr(c)
                    if gptr.address != 0
                      th = gptr[0]
                      sx = gptr[1]
                      sy = gptr[2]
                      gw = gptr[3]
                      gh = gptr[4]
                      xo = gptr[5]
                      yo = gptr[6]
                      xa = gptr[7]
                      if c != 32 && c != 0x3000 && gw > 0 && gh > 0
                        dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                        dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                        dw = 1 if dw < 1
                        dh = 1 if dh < 1
                        ox = -(local_x + xo.to_f32 * scale)
                        oy = -(local_y + yo.to_f32 * scale)
                        Citrine.draw_texture_pro(th, sx, sy, gw, gh, cx, cy, dw, dh, angle_deg, ox, oy, color, 0)
                      end
                      local_x += xa.to_f32 * scale
                    else
                      local_x += (c >= 0x3000 ? @size : (@size // 2)).to_f32 * scale
                    end
                  end
                  i += step
                end
              end

              break if line_end >= n
              local_y += line_step
              line_start = line_end + 1
            end
            nil
          end

          # Per-character smooth HSV rainbow text renderer (`align`: 0 = left, 1 = centered, 2 = right).
          def draw_rainbow(
            text : String,
            x : Int32,
            y : Int32,
            size : Int32 = @size,
            time : Float32 = 0.0_f32,
            alpha : UInt8 = 255_u8,
            align : Int32 = 0,
            freq : Float32 = 0.08_f32,
            speed : Float32 = 0.85_f32
          ) : Nil
            return if @tex_handle <= 0 || text.bytesize == 0 || @size <= 0 || alpha == 0_u8
            scale = size.to_f32 / @size.to_f32
            line_step = @line_height.to_f32 * scale
            pen_y = y.to_f32
            n = text.bytesize
            line_start = 0
            char_idx = 0

            while line_start <= n
              line_end = line_start
              while line_end < n && text.byte_at(line_end) != 10_u8
                line_end += 1
              end

              if line_end > line_start
                lw = align == 0 ? 0 : measure_slice(text, line_start, line_end, size)
                pen_x = if align == 1
                          (x - lw // 2).to_f32
                        elsif align == 2
                          (x - lw).to_f32
                        else
                          x.to_f32
                        end

                i = line_start
                while i < line_end
                  pk = decode_utf8_packed(text, i, line_end)
                  step = pk >> 21
                  c = pk & 0x1FFFFF
                  if c >= 32 && !zero_width_code?(c)
                    gptr = find_glyph_ptr(c)
                    if gptr.address != 0
                      th = gptr[0]
                      sx = gptr[1]
                      sy = gptr[2]
                      gw = gptr[3]
                      gh = gptr[4]
                      xo = gptr[5]
                      yo = gptr[6]
                      xa = gptr[7]
                      if c != 32 && c != 0x3000 && gw > 0 && gh > 0
                        hue = (time * speed + char_idx.to_f32 * freq) * 6.0_f32
                        h_fl = hue.floor
                        hue -= (h_fl - (h_fl.to_i32 // 6 * 6).to_f32)
                        while hue >= 6.0_f32
                          hue -= 6.0_f32
                        end
                        while hue < 0.0_f32
                          hue += 6.0_f32
                        end
                        sec = hue.to_i32
                        f = hue - sec.to_f32
                        up = (51.0_f32 + 204.0_f32 * f).to_i32.clamp(51, 255).to_u8
                        dn = (255.0_f32 - 204.0_f32 * f).to_i32.clamp(51, 255).to_u8
                        col = case sec
                              when 0 then Color.new(255_u8, up, 51_u8, alpha)
                              when 1 then Color.new(dn, 255_u8, 51_u8, alpha)
                              when 2 then Color.new(51_u8, 255_u8, up, alpha)
                              when 3 then Color.new(51_u8, dn, 255_u8, alpha)
                              when 4 then Color.new(up, 51_u8, 255_u8, alpha)
                              else        Color.new(255_u8, 51_u8, dn, alpha)
                              end

                        dx = (pen_x + xo.to_f32 * scale + 0.5_f32).to_i32
                        dy = (pen_y + yo.to_f32 * scale + 0.5_f32).to_i32
                        dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                        dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                        dw = 1 if dw < 1
                        dh = 1 if dh < 1
                        Citrine.draw_texture_pro(th, sx, sy, gw, gh, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, col, 0)
                      end
                      pen_x += xa.to_f32 * scale
                    else
                      pen_x += (c >= 0x3000 ? @size : (@size // 2)).to_f32 * scale
                    end
                  end
                  char_idx += 1
                  i += step
                end
              end

              break if line_end >= n
              pen_y += line_step
              line_start = line_end + 1
            end
            nil
          end

          # Draws a single byte-range `[start_i, end_i)` aligned horizontally (`0` = left, `1` = center, `2` = right) with zero allocations.
          private def draw_slice_aligned(
            text : String,
            start_i : Int32,
            end_i : Int32,
            x : Int32,
            y : Int32,
            size : Int32,
            color : Color,
            align : Int32
          ) : Nil
            return if end_i <= start_i || @tex_handle <= 0 || @size <= 0
            scale = size.to_f32 / @size.to_f32
            lw = align == 0 ? 0 : measure_slice(text, start_i, end_i, size)
            pen_x = align == 1 ? (x - lw // 2).to_f32 : (align == 2 ? (x - lw).to_f32 : x.to_f32)
            pen_y = y.to_f32
            i = start_i
            while i < end_i
              pk = decode_utf8_packed(text, i, end_i)
              step = pk >> 21
              c = pk & 0x1FFFFF
              if c >= 32 && !zero_width_code?(c)
                gptr = find_glyph_ptr(c)
                if gptr.address != 0
                  th = gptr[0]
                  sx = gptr[1]
                  sy = gptr[2]
                  gw = gptr[3]
                  gh = gptr[4]
                  xo = gptr[5]
                  yo = gptr[6]
                  xa = gptr[7]
                  if c != 32 && c != 0x3000 && gw > 0 && gh > 0
                    dx = (pen_x + xo.to_f32 * scale + 0.5_f32).to_i32
                    dy = (pen_y + yo.to_f32 * scale + 0.5_f32).to_i32
                    dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                    dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                    dw = 1 if dw < 1
                    dh = 1 if dh < 1
                    Citrine.draw_texture_pro(th, sx, sy, gw, gh, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, color, 0)
                  end
                  pen_x += xa.to_f32 * scale
                else
                  pen_x += (c >= 0x3000 ? @size : (@size // 2)).to_f32 * scale
                end
              end
              i += step
            end
            nil
          end

          private def cjk_breakable?(c : Int32) : Bool
            (c >= 0x2E80 && c <= 0x9FFF) ||
              (c >= 0xAC00 && c <= 0xD7AF) ||
              (c >= 0xF900 && c <= 0xFAFF) ||
              (c >= 0xFF01 && c <= 0xFF60)
          end

          # Zero-allocation single-line UTF-8 truncation with ellipsis (`…` or `..`) cleanly aligned on UTF-8 codepoint boundaries.
          def draw_ellipsis(
            text : String,
            x : Int32,
            y : Int32,
            max_width : Int32,
            size : Int32 = @size,
            color : Color = Color::White
          ) : Nil
            return if text.bytesize == 0 || max_width <= 0 || color.a == 0_u8
            if @tex_handle <= 0 || @size <= 0
              Citrine.draw_text(text, x, y, size, color)
              return nil
            end
            if measure(text, size) <= max_width
              draw_aligned(text, x, y, size, color, 0, 0)
              return nil
            end

            scale = size.to_f32 / @size.to_f32
            has_uni_ell = lookup_exact_glyph_ptr(0x2026).address != 0
            ell_str = has_uni_ell ? "…" : ".."
            ell_w = measure(ell_str, size)
            budget = (max_width - ell_w).to_f32
            if budget <= 1.0_f32
              draw_clipped(text, x, y, max_width, size, color)
              return nil
            end

            cur_w = 0.0_f32
            cut_end = 0
            i = 0
            n = text.bytesize
            while i < n
              pk = decode_utf8_packed(text, i, n)
              step = pk >> 21
              c = pk & 0x1FFFFF
              break if c == 10
              if c >= 32 && !zero_width_code?(c)
                gptr = find_glyph_ptr(c)
                adv = gptr.address != 0 ? gptr[7] : (c >= 0x3000 ? @size : (@size // 2))
                nxt_w = cur_w + adv.to_f32 * scale
                break if nxt_w > budget
                cur_w = nxt_w
              end
              i += step
              cut_end = i
            end

            if cut_end > 0
              draw_slice_aligned(text, 0, cut_end, x, y, size, color, 0)
            end
            draw_aligned(ell_str, x + (cur_w + 0.5_f32).to_i32, y, size, color, 0, 0)
            nil
          end

          # Zero-allocation multi-line UTF-8 & CJK/Hangul-aware word/character wrapper (`align`: 0=left, 1=center, 2=right).
          # Returns the number of rendered lines.
          def draw_wrapped(
            text : String,
            x : Int32,
            y : Int32,
            max_width : Int32,
            size : Int32 = @size,
            color : Color = Color::White,
            align : Int32 = 0,
            max_lines : Int32 = 0,
            extra_line_gap : Int32 = 0
          ) : Int32
            return 0 if text.bytesize == 0 || max_width <= 0 || color.a == 0_u8 || @tex_handle <= 0 || @size <= 0
            scale = size.to_f32 / @size.to_f32
            line_step = ((@line_height.to_f32 * scale + 0.5_f32).to_i32 + extra_line_gap)
            limit_w = max_width.to_f32
            n = text.bytesize
            line_start = 0
            cur_y = y
            lines_drawn = 0

            while line_start < n
              break if max_lines > 0 && lines_drawn >= max_lines

              if lines_drawn > 0
                while line_start < n && text.byte_at(line_start) == 32_u8
                  line_start += 1
                end
                break if line_start >= n
              end

              i = line_start
              cur_w = 0.0_f32
              last_break = -1
              hit_nl = false

              while i < n
                pk = decode_utf8_packed(text, i, n)
                step = pk >> 21
                c = pk & 0x1FFFFF
                if c == 10
                  hit_nl = true
                  break
                end

                adv_px = 0.0_f32
                if c >= 32 && !zero_width_code?(c)
                  gptr = find_glyph_ptr(c)
                  adv = gptr.address != 0 ? gptr[7] : (c >= 0x3000 ? @size : (@size // 2))
                  adv_px = adv.to_f32 * scale
                end

                if c == 32 || c == 0x3000
                  last_break = i
                end

                if cur_w + adv_px > limit_w && i > line_start
                  break
                end

                cur_w += adv_px
                i += step
                if c == 45 || c == 47 || cjk_breakable?(c)
                  last_break = i
                end
              end

              line_end = if hit_nl || i >= n
                           i
                         elsif last_break > line_start
                           last_break
                         else
                           i
                         end

              trim_end = line_end
              while trim_end > line_start && text.byte_at(trim_end - 1) == 32_u8
                trim_end -= 1
              end

              if trim_end > line_start
                draw_slice_aligned(text, line_start, trim_end, x, cur_y, size, color, align)
              end
              lines_drawn += 1
              cur_y += line_step

              line_start = hit_nl ? (i + 1) : line_end
              while !hit_nl && line_start < n && text.byte_at(line_start) == 32_u8
                line_start += 1
              end
            end

            lines_drawn
          end

          def unload : Nil
            if @allocated
              pi = 0
              while pi < @page_count
                ph = @page_handles[pi]
                if ph > 0
                  Citrine.unload_texture(ph)
                  @page_handles[pi] = 0
                end
                pi += 1
              end
              @tex_handle = 0
              @page_count = 0
              @uni_mask = 0
              GC.free(@table.as(Void*))
              GC.free(@page_handles.as(Void*))
              GC.free(@uni_codes.as(Void*))
              GC.free(@uni_metrics.as(Void*))
              @allocated = false
            elsif @tex_handle > 0
              Citrine.unload_texture(@tex_handle)
              @tex_handle = 0
            end
            @glyph_count = 0
            nil
          end

          def finalize
            unload
          end
        end
      CR
      )).clone
    end

    def self.video_stream_def : Crystal::ClassDef
      (@@video_stream_def ||= parse_class_def(<<-'CR'
        class VideoStream
          getter path : String
          getter width : Int32
          getter height : Int32
          getter fps : Int32
          getter fps_num : Int32
          getter fps_den : Int32
          getter frame_count : Int32
          getter current_frame : Int32
          getter tex_handle : Int32
          getter cvf_version : Int32
          getter duration_ms : Int32
          getter aspect_num : Int32
          getter aspect_den : Int32
          getter audio_sample_rate : Int32
          getter audio_channels : Int32
          getter total_sectors : Int32
          getter keyframe_count : Int32
          property loop_video : Bool

          @psm : Int32
          @sectors_per_frame : Int32
          @frame_stride : Int32
          @audio_pitch : Int32
          @audio_slot_bytes : Int32
          @pixel_bytes : Int32
          @clut_bytes : Int32
          @has_audio : Bool
          @is_stereo : Bool
          @playing : Bool
          @paused : Bool
          @finished : Bool
          @base_lba : Int32
          @ping_pong : Int32
          @frame_accum : Float32
          @data_start_sector : Int32
          @first_packet_sectors : Int32
          @gop_frames : Int32
          @total_audio_blocks : Int32
          @read_next_frame : Int32
          @read_next_sector : Int32
          @read_next_sectors : Int32
          @played_audio_blocks : Int32
          @last_hw_blocks : Int32
          @stall_ms : Int32
          @elapsed_ms_cached : Int32
          @volume_reg : Int32
          @ring_primed_for_current : Bool
          @frame_buf : Bytes
          @canvas_buf : Bytes
          @index_buf : Bytes
          @ring_state : Bytes

          def self.open(path : String, loop : Bool = false) : VideoStream
            VideoStream.new(path, loop)
          end

          def self.load(path : String, loop : Bool = false) : VideoStream
            VideoStream.new(path, loop)
          end

          def initialize(raw_path : String, loop_opt : Bool = false)
            eff = raw_path
            if !File.exists?(eff)
              if eff.ends_with?(".mp4") || eff.ends_with?(".mpg") || eff.ends_with?(".pss") || eff.ends_with?(".avi") || eff.ends_with?(".mkv") || eff.ends_with?(".mov")
                eff = eff[0, eff.size - 4] + ".cvf"
              elsif eff.ends_with?(".webm")
                eff = eff[0, eff.size - 5] + ".cvf"
              end
            end
            @path = eff
            @width = 0
            @height = 0
            @fps = 15
            @fps_num = 15
            @fps_den = 1
            @psm = 0x13
            @frame_count = 0
            @current_frame = 0
            @tex_handle = 0
            @cvf_version = 0
            @duration_ms = 0
            @aspect_num = 16
            @aspect_den = 9
            @audio_sample_rate = 0
            @audio_channels = 0
            @total_sectors = 0
            @keyframe_count = 0
            @sectors_per_frame = 1
            @frame_stride = 2048
            @audio_pitch = 0
            @audio_slot_bytes = 0
            @pixel_bytes = 0
            @clut_bytes = 0
            @has_audio = false
            @is_stereo = false
            @loop_video = loop_opt
            @playing = false
            @paused = false
            @finished = true
            @base_lba = 0
            @ping_pong = 0
            @frame_accum = 0.0_f32
            @data_start_sector = 1
            @first_packet_sectors = 1
            @gop_frames = 24
            @total_audio_blocks = 0
            @read_next_frame = 0
            @read_next_sector = 1
            @read_next_sectors = 0
            @played_audio_blocks = 0
            @last_hw_blocks = 0
            @stall_ms = 0
            @elapsed_ms_cached = 0
            @volume_reg = 0x3800
            @ring_primed_for_current = false
            @frame_buf = Bytes.new(16)
            @canvas_buf = Bytes.new(0)
            @index_buf = Bytes.new(0)
            @ring_state = Bytes.new(0)

            sec0 = Bytes.new(2048)
            got_sec = Citrine.read_file_sectors(@path, 0, 1, sec0.to_unsafe)
            if got_sec <= 0
              GC.free(sec0.to_unsafe.as(Void*))
              return
            end

            unless sec0[0] == 67_u8 && sec0[1] == 86_u8 && sec0[2] == 70_u8
              GC.free(sec0.to_unsafe.as(Void*))
              return
            end

            if sec0[3] == 50_u8
              @cvf_version = 2
              flags = u16_at(sec0, 6)
              @width = u16_at(sec0, 8)
              @height = u16_at(sec0, 10)
              @fps_num = i32_at(sec0, 12)
              @fps_num = 24 if @fps_num <= 0
              @fps_den = i32_at(sec0, 16)
              @fps_den = 1 if @fps_den <= 0
              @fps = (@fps_num + (@fps_den >> 1)) // @fps_den
              @fps = 1 if @fps <= 0
              @frame_count = i32_at(sec0, 20)
              @total_sectors = i32_at(sec0, 24)
              idx_start = i32_at(sec0, 28)
              @keyframe_count = i32_at(sec0, 32)
              @data_start_sector = i32_at(sec0, 36)
              @audio_sample_rate = i32_at(sec0, 40)
              @audio_pitch = u16_at(sec0, 44)
              @audio_channels = u16_at(sec0, 46)
              @total_audio_blocks = i32_at(sec0, 48)
              max_pkt = u16_at(sec0, 52)
              max_pkt = 1 if max_pkt <= 0
              @sectors_per_frame = max_pkt
              @frame_stride = max_pkt * 2048
              @gop_frames = u16_at(sec0, 54)
              @gop_frames = 24 if @gop_frames <= 0
              @duration_ms = i32_at(sec0, 56)
              @psm = sec0[61].to_i32
              @psm = 2 if @psm <= 0
              @aspect_num = sec0[62].to_i32
              @aspect_num = 16 if @aspect_num <= 0
              @aspect_den = sec0[63].to_i32
              @aspect_den = 9 if @aspect_den <= 0
              @first_packet_sectors = u16_at(sec0, 64)
              @first_packet_sectors = 1 if @first_packet_sectors <= 0

              @has_audio = (flags & 1) != 0 && @audio_channels > 0 && @audio_sample_rate > 0 && @total_audio_blocks > 0
              @is_stereo = @has_audio && ((flags & 4) != 0) && @audio_channels == 2
              @loop_video = loop_opt || ((flags & 2) != 0)
              @finished = @frame_count <= 0
              if @duration_ms <= 0 && @frame_count > 0
                @duration_ms = frame_to_ms(@frame_count)
              end
              GC.free(sec0.to_unsafe.as(Void*))
              return if @frame_count <= 0 || @width <= 0 || @height <= 0

              idx_secs = @data_start_sector - idx_start
              if idx_secs > 0 && idx_start > 0 && idx_secs <= 512
                @index_buf = Bytes.new(idx_secs * 2048)
                Citrine.read_file_sectors(@path, idx_start, idx_secs, @index_buf.to_unsafe)
              end

              GC.free(@frame_buf.to_unsafe.as(Void*))
              @frame_buf = Bytes.new(@frame_stride * 4)
              @canvas_buf = Bytes.new(@width * @height * 2)
              @ring_state = Bytes.new(16)

              init_secs = @first_packet_sectors <= @sectors_per_frame ? @first_packet_sectors : @sectors_per_frame
              Citrine.read_file_sectors(@path, @data_start_sector, init_secs, @frame_buf.to_unsafe)
              decode_slot_to_canvas(0)
              @tex_handle = Citrine.upload_texture_raw(@width, @height, 2, @canvas_buf.to_unsafe, Pointer(UInt8).null, 1)
              return
            elsif sec0[3] == 49_u8
              @cvf_version = 1
              flags = u16_at(sec0, 6)
              @width = u16_at(sec0, 8)
              @height = u16_at(sec0, 10)
              @fps = u16_at(sec0, 12)
              @fps = 15 if @fps <= 0
              @fps_num = @fps
              @fps_den = 1
              @psm = sec0[14].to_i32
              @frame_count = i32_at(sec0, 16)
              @sectors_per_frame = u16_at(sec0, 20)
              @sectors_per_frame = 1 if @sectors_per_frame <= 0
              @frame_stride = @sectors_per_frame * 2048
              @audio_pitch = u16_at(sec0, 22)
              @audio_slot_bytes = i32_at(sec0, 24)
              @pixel_bytes = i32_at(sec0, 28)
              @clut_bytes = i32_at(sec0, 32)
              @has_audio = (flags & 1) != 0 && @audio_slot_bytes > 0
              @audio_channels = @has_audio ? 1 : 0
              @audio_sample_rate = @has_audio ? ((@audio_pitch * 48000) >> 12) : 0
              @loop_video = loop_opt || ((flags & 2) != 0)
              @finished = @frame_count <= 0
              @total_sectors = 1 + @frame_count * @sectors_per_frame
              @duration_ms = @frame_count > 0 ? ((@frame_count * 1000) // @fps) : 0
              @aspect_num = @width > 0 ? @width : 4
              @aspect_den = @height > 0 ? @height : 3
              GC.free(sec0.to_unsafe.as(Void*))
              return if @frame_count <= 0 || @width <= 0 || @height <= 0

              unless @path.starts_with?("hdd0:") || @path.starts_with?("mass:") || @path.starts_with?("host:") || @path.starts_with?("mc") || VFS.hdd_cache_enabled?
                @base_lba = VFS.resolve_lba(@path)
              end

              GC.free(@frame_buf.to_unsafe.as(Void*))
              @frame_buf = Bytes.new(@frame_stride)
              read_frame_raw(0)
              clut_off = 16 + @audio_slot_bytes
              pix_off = clut_off + @clut_bytes
              clut_ptr = @clut_bytes > 0 ? (@frame_buf.to_unsafe + clut_off) : Pointer(UInt8).null
              pix_ptr = @frame_buf.to_unsafe + pix_off
              @tex_handle = Citrine.upload_texture_raw(@width, @height, @psm, pix_ptr, clut_ptr, 1)
            else
              GC.free(sec0.to_unsafe.as(Void*))
            end
          end

          def u16_at(buf : Bytes, off : Int32) : Int32
            buf[off].to_i32 | (buf[off + 1].to_i32 << 8)
          end

          def i32_at(buf : Bytes, off : Int32) : Int32
            buf[off].to_i32 | (buf[off + 1].to_i32 << 8) | (buf[off + 2].to_i32 << 16) | (buf[off + 3].to_i32 << 24)
          end

          def valid? : Bool
            @tex_handle > 0 && @frame_count > 0
          end

          def playing? : Bool
            @playing && !@paused && !@finished
          end

          def paused? : Bool
            @paused
          end

          def finished? : Bool
            @finished
          end

          def stereo? : Bool
            @is_stereo
          end

          def has_audio? : Bool
            @has_audio
          end

          def fps_float : Float32
            @fps_num.to_f32 / @fps_den.to_f32
          end

          def elapsed_ms : Int32
            if @cvf_version == 2
              @elapsed_ms_cached
            else
              frame_to_ms(@current_frame)
            end
          end

          def elapsed_seconds : Float32
            elapsed_ms.to_f32 * 0.001_f32
          end

          def duration_seconds : Float32
            @duration_ms.to_f32 * 0.001_f32
          end

          def volume=(vol : Float32) : Nil
            vf = vol
            vf = 0.0_f32 if vf < 0.0_f32
            vf = 1.0_f32 if vf > 1.0_f32
            @volume_reg = (vf * 16383.0_f32).to_i32
            if @cvf_version == 2 && @has_audio
              Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
            end
            nil
          end

          def volume : Float32
            @volume_reg.to_f32 / 16383.0_f32
          end

          def blocks_to_ms(blks : Int32) : Int32
            return 0 if blks <= 0 || @audio_sample_rate <= 0
            q = blks // @audio_sample_rate
            r = blks % @audio_sample_rate
            q * 28000 + (r * 28000) // @audio_sample_rate
          end

          def ms_to_frame(ms : Int32) : Int32
            return 0 if ms <= 0 || @fps_den <= 0
            sec = ms // 1000
            rem_ms = ms % 1000
            prod_sec = sec * @fps_num
            f_q = prod_sec // @fps_den
            f_rem = prod_sec % @fps_den
            f_q + (f_rem * 1000 + rem_ms * @fps_num) // (@fps_den * 1000)
          end

          def frame_to_ms(f_idx : Int32) : Int32
            return 0 if f_idx <= 0 || @fps_num <= 0
            q = f_idx // @fps_num
            r = f_idx % @fps_num
            base_ms = q * (@fps_den * 1000)
            rq = (r * @fps_den) // @fps_num
            rr = (r * @fps_den) % @fps_num
            base_ms + rq * 1000 + (rr * 1000) // @fps_num
          end

          def decode_slot_to_canvas(slot : Int32) : Bool
            base = (slot & 3) * @frame_stride
            return false unless @frame_buf[base] == 70_u8 && @frame_buf[base + 1] == 82_u8 && @frame_buf[base + 2] == 77_u8 && @frame_buf[base + 3] == 50_u8
            aud_blks = u16_at(@frame_buf, base + 14)
            vid_len = i32_at(@frame_buf, base + 16)
            aud_bytes = aud_blks * 16 * @audio_channels
            return false if vid_len <= 0 || (32 + aud_bytes + vid_len) > @frame_stride
            Citrine.video_decode_cvf2(@canvas_buf.to_unsafe, @width, @height, @frame_buf.to_unsafe + (base + 32 + aud_bytes), vid_len) != 0
          end

          def push_slot_audio(slot : Int32) : Nil
            return unless @has_audio
            base = (slot & 3) * @frame_stride
            aud_blks = u16_at(@frame_buf, base + 14)
            return if aud_blks <= 0
            left_ptr = @frame_buf.to_unsafe + (base + 32)
            right_ptr = @is_stereo ? (left_ptr + aud_blks * 16) : Pointer(UInt8).null
            @played_audio_blocks = Citrine.spu_stereo_ring(5, aud_blks, @is_stereo ? 1 : 0, left_ptr, right_ptr, @ring_state.to_unsafe)
            nil
          end

          def read_and_queue_next_packet(push_audio : Bool) : Bool
            return false if @read_next_frame >= @frame_count || @read_next_sectors <= 0
            secs = @read_next_sectors <= @sectors_per_frame ? @read_next_sectors : @sectors_per_frame
            slot = @read_next_frame & 3
            base = slot * @frame_stride
            got = Citrine.read_file_sectors(@path, @read_next_sector, secs, @frame_buf.to_unsafe + base)
            return false if got <= 0
            return false unless @frame_buf[base] == 70_u8 && @frame_buf[base + 1] == 82_u8 && @frame_buf[base + 2] == 77_u8 && @frame_buf[base + 3] == 50_u8
            this_s = u16_at(@frame_buf, base + 8)
            this_s = secs if this_s <= 0
            next_s = u16_at(@frame_buf, base + 10)
            push_slot_audio(slot) if push_audio
            @read_next_sector += this_s
            @read_next_sectors = next_s
            @read_next_frame += 1
            true
          end

          def lookup_keyframe_index(target_frame : Int32) : Int32
            return -1 if @keyframe_count <= 0 || @index_buf.size < 16
            max_entries = @index_buf.size >> 4
            cnt = @keyframe_count <= max_entries ? @keyframe_count : max_entries
            lo = 0
            hi = cnt - 1
            best = 0
            while lo <= hi
              mid = (lo + hi) >> 1
              kf_f = i32_at(@index_buf, (mid << 4) + 4)
              if kf_f <= target_frame
                best = mid
                lo = mid + 1
              else
                hi = mid - 1
              end
            end
            best
          end

          def prime_cvf2_from(start_frame : Int32, start_sector : Int32, start_pkt_secs : Int32, start_audio : Bool, exact_target : Int32) : Bool
            secs = start_pkt_secs <= @sectors_per_frame ? start_pkt_secs : @sectors_per_frame
            secs = 1 if secs <= 0
            slot = start_frame & 3
            base = slot * @frame_stride
            got = Citrine.read_file_sectors(@path, start_sector, secs, @frame_buf.to_unsafe + base)
            return false if got <= 0
            return false unless decode_slot_to_canvas(slot)

            this_s = u16_at(@frame_buf, base + 8)
            this_s = secs if this_s <= 0
            next_s = u16_at(@frame_buf, base + 10)
            aud_pos = i32_at(@frame_buf, base + 20)

            cur_f = start_frame
            cur_next_sec = start_sector + this_s
            cur_next_secs = next_s

            while cur_f < exact_target && cur_next_secs > 0 && (cur_f - start_frame) < 32
              nf = cur_f + 1
              nslot = nf & 3
              nbase = nslot * @frame_stride
              nsecs = cur_next_secs <= @sectors_per_frame ? cur_next_secs : @sectors_per_frame
              ngot = Citrine.read_file_sectors(@path, cur_next_sec, nsecs, @frame_buf.to_unsafe + nbase)
              break if ngot <= 0
              break unless decode_slot_to_canvas(nslot)
              nthis = u16_at(@frame_buf, nbase + 8)
              nthis = nsecs if nthis <= 0
              cur_next_secs = u16_at(@frame_buf, nbase + 10)
              cur_next_sec += nthis
              aud_pos = i32_at(@frame_buf, nbase + 20)
              cur_f = nf
              slot = nslot
            end

            Citrine.update_texture_raw(@tex_handle, @canvas_buf.to_unsafe, Pointer(UInt8).null)

            @current_frame = cur_f
            @read_next_frame = cur_f + 1
            @read_next_sector = cur_next_sec
            @read_next_sectors = cur_next_secs
            @elapsed_ms_cached = frame_to_ms(cur_f)
            @played_audio_blocks = aud_pos
            @last_hw_blocks = aud_pos
            @stall_ms = 0
            @frame_accum = 0.0_f32

            if @has_audio
              if start_audio
                arg0 = (@audio_pitch & 0x3FFF) | (@is_stereo ? 0x10000 : 0)
                Citrine.spu_stereo_ring(1, arg0, aud_pos, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
                Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
                push_slot_audio(slot)
                pre = 0
                while pre < 3 && @read_next_frame < @frame_count && @read_next_sectors > 0
                  break unless read_and_queue_next_packet(true)
                  pre += 1
                end
                @ring_primed_for_current = true
              else
                Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null)
                @ring_primed_for_current = false
              end
            end
            true
          end

          def read_frame_raw(f_idx : Int32) : Int32
            if @base_lba > 0
              flba = @base_lba + 1 + f_idx * @sectors_per_frame
              VFS.read_sectors(flba, @sectors_per_frame, @frame_buf)
            else
              boff = 2048 + f_idx * @frame_stride
              File.read_at(@path, boff, @frame_buf, @frame_stride)
            end
          end

          def present_loaded_frame(trigger_audio : Bool) : Nil
            return if @tex_handle <= 0
            clut_off = 16 + @audio_slot_bytes
            pix_off = clut_off + @clut_bytes
            clut_ptr = @clut_bytes > 0 ? (@frame_buf.to_unsafe + clut_off) : Pointer(UInt8).null
            pix_ptr = @frame_buf.to_unsafe + pix_off
            Citrine.update_texture_raw(@tex_handle, pix_ptr, clut_ptr)

            if trigger_audio && @has_audio
              aud_len = i32_at(@frame_buf, 8)
              if aud_len >= 16
                aud_len = 8192 if aud_len > 8192
                flag_i = 16 + aud_len - 15
                @frame_buf[flag_i] = (@frame_buf[flag_i].to_i32 | 1).to_u8
                spu_addr = @ping_pong == 0 ? 0x20000 : 0x22000
                @ping_pong = 1 - @ping_pong
                Citrine.spu_upload_raw(spu_addr, @frame_buf.to_unsafe + 16, aud_len)
                Citrine.spu_voice_control(22, 1, spu_addr, 0, @audio_pitch, 0x3FFF)
              end
            end
            nil
          end

          def play : Bool
            return false if @tex_handle <= 0 || @frame_count <= 0
            @playing = true
            @paused = false
            @finished = false
            if @cvf_version == 2
              return prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, true, 0)
            end
            @current_frame = 0
            @frame_accum = 0.0_f32
            read_frame_raw(0)
            present_loaded_frame(true)
            true
          end

          def pause : Nil
            return if @paused
            @paused = true
            if @cvf_version == 2
              Citrine.spu_stereo_ring(2, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe) if @has_audio && @ring_primed_for_current
            else
              Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
            end
            nil
          end

          def resume : Nil
            return unless @playing && !@finished && @paused
            @paused = false
            if @cvf_version == 2 && @has_audio
              if @ring_primed_for_current
                Citrine.spu_stereo_ring(3, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
              else
                seek_keyframe(@current_frame)
              end
            end
            nil
          end

          def stop : Nil
            @playing = false
            @paused = false
            @current_frame = 0
            @frame_accum = 0.0_f32
            @elapsed_ms_cached = 0
            @ring_primed_for_current = false
            if @cvf_version == 2
              Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null) if @has_audio
            else
              Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
            end
            nil
          end

          def seek_keyframe(idx : Int32) : Bool
            return false if @tex_handle <= 0 || @frame_count <= 0
            clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
            if @cvf_version != 2
              return seek_frame(clamped)
            end
            @finished = false
            kf_i = lookup_keyframe_index(clamped)
            if kf_i >= 0
              e_off = kf_i << 4
              kf_sec = i32_at(@index_buf, e_off)
              kf_frm = i32_at(@index_buf, e_off + 4)
              kf_psec = u16_at(@index_buf, e_off + 12)
              prime_cvf2_from(kf_frm, kf_sec, kf_psec, @playing && !@paused, kf_frm)
            else
              prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, @playing && !@paused, 0)
            end
          end

          def seek_ms(ms : Int32) : Bool
            return false if @tex_handle <= 0 || @frame_count <= 0
            clamped_ms = ms < 0 ? 0 : (ms > @duration_ms ? @duration_ms : ms)
            want_f = ms_to_frame(clamped_ms)
            seek_keyframe(want_f)
          end

          def scrub_ms(ms : Int32) : Bool
            seek_ms(ms)
          end

          def seek_frame(idx : Int32) : Bool
            return false if @tex_handle <= 0 || @frame_count <= 0
            clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
            @finished = false
            if @cvf_version == 2
              kf_i = lookup_keyframe_index(clamped)
              if kf_i >= 0
                e_off = kf_i << 4
                kf_sec = i32_at(@index_buf, e_off)
                kf_frm = i32_at(@index_buf, e_off + 4)
                kf_psec = u16_at(@index_buf, e_off + 12)
                return prime_cvf2_from(kf_frm, kf_sec, kf_psec, @playing && !@paused, clamped)
              else
                return prime_cvf2_from(0, @data_start_sector, @first_packet_sectors, @playing && !@paused, clamped)
              end
            end
            @current_frame = clamped
            @frame_accum = 0.0_f32
            read_frame_raw(clamped)
            present_loaded_frame(false)
            true
          end

          def seek(seconds : Float32) : Bool
            ms = (seconds * 1000.0_f32).to_i32
            if @cvf_version == 2
              seek_ms(ms)
            else
              seek_frame((seconds * @fps.to_f32).to_i32)
            end
          end

          def update(dt : Float32 = 0.016667_f32) : Bool
            return false unless @playing && !@paused && !@finished && @frame_count > 0 && @tex_handle > 0

            if @cvf_version == 2
              dt_ms = (dt * 1000.0_f32).to_i32
              dt_ms = 16 if dt_ms <= 0

              if @has_audio
                hw_blks = Citrine.spu_stereo_ring(5, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @ring_state.to_unsafe)
                if hw_blks > @last_hw_blocks
                  @last_hw_blocks = hw_blks
                  @played_audio_blocks = hw_blks
                  @stall_ms = 0
                  @elapsed_ms_cached = blocks_to_ms(hw_blks)
                else
                  @stall_ms += dt_ms
                  if @stall_ms > 280
                    @elapsed_ms_cached += dt_ms
                  end
                end
              else
                @frame_accum += dt * 1000.0_f32
                step_ms = @frame_accum.to_i32
                if step_ms > 0
                  @frame_accum -= step_ms.to_f32
                  @elapsed_ms_cached += step_ms
                end
              end

              target = ms_to_frame(@elapsed_ms_cached)
              target = @frame_count - 1 if target >= @frame_count

              advanced = false
              steps = 0
              while @current_frame < target && steps < 6
                nf = @current_frame + 1
                if nf >= @read_next_frame
                  break unless read_and_queue_next_packet(true)
                end
                if decode_slot_to_canvas(nf & 3)
                  @current_frame = nf
                  advanced = true
                else
                  break
                end
                steps += 1
              end
              if advanced
                Citrine.update_texture_raw(@tex_handle, @canvas_buf.to_unsafe, Pointer(UInt8).null)
              end

              top_i = 0
              while top_i < 2 && (@read_next_frame - @current_frame) < 4 && @read_next_frame < @frame_count
                break if @has_audio && i32_at(@ring_state, 8) >= 640
                break unless read_and_queue_next_packet(true)
                top_i += 1
              end

              at_end_vid = (@current_frame >= @frame_count - 1) && (@read_next_frame >= @frame_count)
              at_end_aud = !@has_audio || (@played_audio_blocks >= @total_audio_blocks - 8) || (i32_at(@ring_state, 8) <= 4 && @stall_ms >= 48)
              if at_end_vid && at_end_aud && @elapsed_ms_cached >= @duration_ms - 80
                if @loop_video
                  play
                  return true
                else
                  @playing = false
                  @finished = true
                  @elapsed_ms_cached = @duration_ms
                  if @has_audio
                    Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null)
                    @ring_primed_for_current = false
                  end
                  return false
                end
              end
              return @playing
            end

            @frame_accum += dt * @fps.to_f32
            if @frame_accum >= 1.0_f32
              steps = @frame_accum.to_i32
              @frame_accum -= steps.to_f32
              target = @current_frame + steps
              if target >= @frame_count
                if @loop_video
                  target = target % @frame_count
                else
                  target = @frame_count - 1
                  @current_frame = target
                  @playing = false
                  @finished = true
                  Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
                  return false
                end
              end
              @current_frame = target
              read_frame_raw(target)
              present_loaded_frame(true)
            end
            @playing
          end

          def draw(x : Int32 = 0, y : Int32 = 0, width : Int32 = 640, height : Int32 = 448, tint : Color = Color::White) : Nil
            return if @tex_handle <= 0
            Citrine.draw_texture_pro(@tex_handle, 0, 0, @width, @height, x, y, width, height, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0)
            nil
          end

          def draw_fitted(x : Int32 = 0, y : Int32 = 0, view_w : Int32 = 640, view_h : Int32 = 448, mode : Int32 = 0, tint : Color = Color::White) : Nil
            return if @tex_handle <= 0 || @width <= 0 || @height <= 0
            if mode == 4
              Citrine.draw_texture_pro(@tex_handle, 0, 0, @width, @height, x, y, view_w, view_h, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0)
              return nil
            end

            anum = @aspect_num
            aden = @aspect_den
            if mode == 1
              anum = 16; aden = 9
            elsif mode == 2
              anum = 4; aden = 3
            end
            anum = 16 if anum <= 0
            aden = 9 if aden <= 0

            if mode == 3
              if view_w * aden >= view_h * anum
                crop_h = (@height * view_h * anum) // (view_w * aden)
                crop_h = 1 if crop_h <= 0
                crop_h = @height if crop_h > @height
                sy = (@height - crop_h) >> 1
                Citrine.draw_texture_pro(@tex_handle, 0, sy, @width, crop_h, x, y, view_w, view_h, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0)
              else
                crop_w = (@width * view_w * aden) // (view_h * anum)
                crop_w = 1 if crop_w <= 0
                crop_w = @width if crop_w > @width
                sx = (@width - crop_w) >> 1
                Citrine.draw_texture_pro(@tex_handle, sx, 0, crop_w, @height, x, y, view_w, view_h, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0)
              end
              return nil
            end

            dw = view_w
            dh = (view_w * aden) // anum
            if dh > view_h
              dh = view_h
              dw = (view_h * anum) // aden
            end
            dx = x + ((view_w - dw) >> 1)
            dy = y + ((view_h - dh) >> 1)
            Citrine.draw_texture_pro(@tex_handle, 0, 0, @width, @height, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, tint, 0)
            nil
          end

          def texture : Texture
            Texture.new(@tex_handle, @width, @height)
          end

          def close : Nil
            stop
            if @tex_handle > 0
              Citrine.unload_texture(@tex_handle)
              @tex_handle = 0
            end
            if @frame_buf.size > 0
              GC.free(@frame_buf.to_unsafe.as(Void*))
              @frame_buf = Bytes.new(0)
            end
            if @canvas_buf.size > 0
              GC.free(@canvas_buf.to_unsafe.as(Void*))
              @canvas_buf = Bytes.new(0)
            end
            if @index_buf.size > 0
              GC.free(@index_buf.to_unsafe.as(Void*))
              @index_buf = Bytes.new(0)
            end
            if @ring_state.size > 0
              GC.free(@ring_state.to_unsafe.as(Void*))
              @ring_state = Bytes.new(0)
            end
            nil
          end

          def unload : Nil
            close
          end
        end
      CR
      )).clone
    end

    def self.stdlib_function_name?(fn_name : String) : Bool
      clean = fn_name.starts_with?("Citrine::") ? fn_name[9..-1] : fn_name
      clean.starts_with?("Exception#") ||
        clean.starts_with?("DivisionByZeroError#") ||
        clean.starts_with?("BitArray#") ||
        clean.starts_with?("FileStream#") ||
        clean.starts_with?("Vector3#") ||
        clean.starts_with?("Vector3.") ||
        clean.starts_with?("Vector3::") ||
        clean.starts_with?("Camera3D#") ||
        clean.starts_with?("Camera3D.") ||
        clean.starts_with?("Camera3D::") ||
        clean.starts_with?("Rect#") ||
        clean.starts_with?("Rect.") ||
        clean.starts_with?("Rect::") ||
        clean.starts_with?("Rectangle#") ||
        clean.starts_with?("Rectangle.") ||
        clean.starts_with?("Rectangle::") ||
        clean.starts_with?("Texture#") ||
        clean.starts_with?("Texture.") ||
        clean.starts_with?("Texture::") ||
        clean.starts_with?("SpriteSheet#") ||
        clean.starts_with?("SpriteSheet.") ||
        clean.starts_with?("SpriteSheet::") ||
        clean.starts_with?("Random#") ||
        clean.starts_with?("Random.") ||
        clean.starts_with?("Random::") ||
        clean.starts_with?("Sound#") ||
        clean.starts_with?("Sound.") ||
        clean.starts_with?("Sound::") ||
        clean.starts_with?("Music#") ||
        clean.starts_with?("Music.") ||
        clean.starts_with?("Music::") ||
        clean.starts_with?("Font#") ||
        clean.starts_with?("Font.") ||
        clean.starts_with?("Font::") ||
        clean.starts_with?("VideoStream#") ||
        clean.starts_with?("VideoStream.") ||
        clean.starts_with?("VideoStream::") ||
        clean.starts_with?("Video#") ||
        clean.starts_with?("Video.") ||
        clean.starts_with?("Video::") ||
        clean.starts_with?("Set__") ||
        clean.starts_with?("Deque__")
    end

    def self.program_mentions?(program : ParsedProgram, identifier : String) : Bool
      program.top_level_nodes.any? { |n| ast_mentions?(n, identifier) } ||
        program.defs.values.any? { |d| ast_mentions?(d, identifier) } ||
        program.structs.values.any? { |c| ast_mentions?(c, identifier) } ||
        program.generic_structs.values.any? { |g| ast_mentions?(g, identifier) } ||
        program.modules.values.any? { |m| ast_mentions?(m, identifier) }
    end

    private def self.ast_mentions?(node : Crystal::ASTNode?, id : String) : Bool
      return false unless node
      node.to_s.includes?(id)
    end
  end
end
