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
    @@sound_def : Crystal::ClassDef? = nil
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
              if path.ends_with?(".png") || path.ends_with?(".bmp")
                alt = path[0, path.size - 4] + ".cbt"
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

          def draw(x : Int32, y : Int32, tint : Color = Color::White) : Nil
            Citrine.draw_texture(@handle, x, y, tint) if @handle > 0
            nil
          end

          def unload : Nil
            Citrine.unload_texture(@handle) if @handle > 0
            nil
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

          def play : Nil
            Citrine.play_sound(@handle) if @handle > 0
            nil
          end

          def stop : Nil
            Citrine.stop_sound(@handle) if @handle > 0
            nil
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

    def self.font_def : Crystal::ClassDef
      (@@font_def ||= parse_class_def(<<-'CR'
        class Font
          getter path : String
          getter size : Int32
          getter atlas_width : Int32
          getter atlas_height : Int32
          getter glyph_count : Int32
          getter tex_handle : Int32
          @table : Pointer(Int32)

          def self.load(path : String) : Font
            Font.new(path)
          end

          def initialize(raw_path : String)
            eff = raw_path
            if !File.exists?(eff) && (eff.ends_with?(".ttf") || eff.ends_with?(".otf") || eff.ends_with?(".fnt"))
              eff = eff[0, eff.size - 4] + ".cbf"
            end
            @path = eff
            @size = 16
            @atlas_width = 0
            @atlas_height = 0
            @glyph_count = 0
            @tex_handle = 0
            @table = Pointer(Int32).malloc(1024, 0)

            return unless File.exists?(@path)

            File.open(@path) do |io|
              magic = io.read_string(4)
              return unless magic == "CBF1"
              _ver = io.read_u16
              @size = io.read_u16
              @size = 16 if @size <= 0
              @atlas_width = io.read_u16
              @atlas_height = io.read_u16
              @glyph_count = io.read_i32
              return if @atlas_width <= 0 || @atlas_height <= 0 || @glyph_count <= 0

              g_bytes = @glyph_count * 30
              g_buf = Bytes.new(g_bytes)
              got_g = io.read_slice(g_buf, g_bytes)
              return if got_g < g_bytes

              fw = @atlas_width.to_f32
              fh = @atlas_height.to_f32
              idx = 0
              while idx < @glyph_count
                off = idx * 30
                code = g_buf[off].to_i32 | (g_buf[off + 1].to_i32 << 8) | (g_buf[off + 2].to_i32 << 16) | (g_buf[off + 3].to_i32 << 24)
                if code >= 0 && code < 128
                  u0_bits = g_buf[off + 4].to_i32 | (g_buf[off + 5].to_i32 << 8) | (g_buf[off + 6].to_i32 << 16) | (g_buf[off + 7].to_i32 << 24)
                  v0_bits = g_buf[off + 8].to_i32 | (g_buf[off + 9].to_i32 << 8) | (g_buf[off + 10].to_i32 << 16) | (g_buf[off + 11].to_i32 << 24)
                  u0 = Float32.from_bits(u0_bits)
                  v0 = Float32.from_bits(v0_bits)
                  gw = g_buf[off + 20].to_i32 | (g_buf[off + 21].to_i32 << 8)
                  gh = g_buf[off + 22].to_i32 | (g_buf[off + 23].to_i32 << 8)
                  xo = g_buf[off + 24].to_i32 | (g_buf[off + 25].to_i32 << 8)
                  xo -= 65536 if xo >= 32768
                  yo = g_buf[off + 26].to_i32 | (g_buf[off + 27].to_i32 << 8)
                  yo -= 65536 if yo >= 32768
                  xa = g_buf[off + 28].to_i32 | (g_buf[off + 29].to_i32 << 8)

                  base = code << 3
                  @table[base] = 1
                  @table[base + 1] = (u0 * fw + 0.5_f32).to_i32
                  @table[base + 2] = (v0 * fh + 0.5_f32).to_i32
                  @table[base + 3] = gw
                  @table[base + 4] = gh
                  @table[base + 5] = xo
                  @table[base + 6] = yo
                  @table[base + 7] = xa
                end
                idx += 1
              end

              pix_bytes = @atlas_width * @atlas_height
              pixels = Bytes.new(pix_bytes)
              io.read_slice(pixels, pix_bytes)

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

              @tex_handle = Citrine.upload_texture_raw(@atlas_width, @atlas_height, 0x13, pixels.to_unsafe, clut.to_unsafe, 1)
              GC.free(g_buf.to_unsafe.as(Void*))
              GC.free(pixels.to_unsafe.as(Void*))
              GC.free(clut.to_unsafe.as(Void*))
            end
          end

          def valid? : Bool
            @tex_handle > 0 && @glyph_count > 0
          end

          def measure(text : String, target_size : Int32 = @size) : Int32
            return 0 if text.bytesize == 0 || @size <= 0
            scale = target_size.to_f32 / @size.to_f32
            max_w = 0.0_f32
            cur_w = 0.0_f32
            i = 0
            n = text.bytesize
            while i < n
              c = text.byte_at(i)
              if c == 10
                max_w = cur_w if cur_w > max_w
                cur_w = 0.0_f32
              elsif c >= 0 && c < 128
                base = c << 3
                adv = @table[base] != 0 ? @table[base + 7] : (@size // 2)
                cur_w += adv.to_f32 * scale
              end
              i += 1
            end
            max_w = cur_w if cur_w > max_w
            max_w.to_i32
          end

          def draw(text : String, x : Int32, y : Int32, size : Int32 = @size, color : Color = Color::White) : Nil
            return if @tex_handle <= 0 || text.bytesize == 0 || @size <= 0
            scale = size.to_f32 / @size.to_f32
            start_x = x.to_f32
            pen_x = start_x
            pen_y = y.to_f32
            line_step = size.to_f32 * 1.2_f32
            i = 0
            n = text.bytesize
            while i < n
              c = text.byte_at(i)
              if c == 10
                pen_x = start_x
                pen_y += line_step
              elsif c >= 0 && c < 128
                base = c << 3
                if @table[base] != 0
                  sx = @table[base + 1]
                  sy = @table[base + 2]
                  gw = @table[base + 3]
                  gh = @table[base + 4]
                  xo = @table[base + 5]
                  yo = @table[base + 6]
                  xa = @table[base + 7]
                  if c != 32 && gw > 0 && gh > 0
                    dx = (pen_x + xo.to_f32 * scale).to_i32
                    dy = (pen_y + yo.to_f32 * scale).to_i32
                    dw = (gw.to_f32 * scale + 0.5_f32).to_i32
                    dh = (gh.to_f32 * scale + 0.5_f32).to_i32
                    dw = 1 if dw < 1
                    dh = 1 if dh < 1
                    Citrine.draw_texture_pro(@tex_handle, sx, sy, gw, gh, dx, dy, dw, dh, 0.0_f32, 0.0_f32, 0.0_f32, color, 0)
                  end
                  pen_x += xa.to_f32 * scale
                else
                  pen_x += (@size // 2).to_f32 * scale
                end
              end
              i += 1
            end
            nil
          end

          def unload : Nil
            if @tex_handle > 0
              Citrine.unload_texture(@tex_handle)
              @tex_handle = 0
            end
            if @glyph_count > 0
              GC.free(@table.as(Void*))
              @glyph_count = 0
            end
            nil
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
          getter frame_count : Int32
          getter current_frame : Int32
          getter tex_handle : Int32
          property loop_video : Bool

          @psm : Int32
          @sectors_per_frame : Int32
          @frame_stride : Int32
          @audio_pitch : Int32
          @audio_slot_bytes : Int32
          @pixel_bytes : Int32
          @clut_bytes : Int32
          @has_audio : Bool
          @playing : Bool
          @paused : Bool
          @finished : Bool
          @base_lba : Int32
          @ping_pong : Int32
          @frame_accum : Float32
          @frame_buf : Bytes

          def self.open(path : String, loop : Bool = false) : VideoStream
            VideoStream.new(path, loop)
          end

          def self.load(path : String, loop : Bool = false) : VideoStream
            VideoStream.new(path, loop)
          end

          def initialize(raw_path : String, loop_opt : Bool = false)
            eff = raw_path
            if !File.exists?(eff)
              if eff.ends_with?(".mp4") || eff.ends_with?(".mpg") || eff.ends_with?(".pss") || eff.ends_with?(".avi")
                eff = eff[0, eff.size - 4] + ".cvf"
              end
            end
            @path = eff
            @width = 0
            @height = 0
            @fps = 15
            @psm = 0x13
            @frame_count = 0
            @current_frame = 0
            @tex_handle = 0
            @sectors_per_frame = 1
            @frame_stride = 2048
            @audio_pitch = 0
            @audio_slot_bytes = 0
            @pixel_bytes = 0
            @clut_bytes = 0
            @has_audio = false
            @loop_video = loop_opt
            @playing = false
            @paused = false
            @finished = true
            @base_lba = 0
            @ping_pong = 0
            @frame_accum = 0.0_f32
            @frame_buf = Bytes.new(16)

            hdr = Bytes.new(64)
            got = File.read_at(@path, 0, hdr, 64)
            return if got < 36
            return unless hdr[0] == 67_u8 && hdr[1] == 86_u8 && hdr[2] == 70_u8 && hdr[3] == 49_u8

            flags = hdr[6].to_i32 | (hdr[7].to_i32 << 8)
            @width = hdr[8].to_i32 | (hdr[9].to_i32 << 8)
            @height = hdr[10].to_i32 | (hdr[11].to_i32 << 8)
            @fps = hdr[12].to_i32 | (hdr[13].to_i32 << 8)
            @fps = 15 if @fps <= 0
            @psm = hdr[14].to_i32
            @frame_count = hdr[16].to_i32 | (hdr[17].to_i32 << 8) | (hdr[18].to_i32 << 16) | (hdr[19].to_i32 << 24)
            @sectors_per_frame = hdr[20].to_i32 | (hdr[21].to_i32 << 8)
            @sectors_per_frame = 1 if @sectors_per_frame <= 0
            @frame_stride = @sectors_per_frame * 2048
            @audio_pitch = hdr[22].to_i32 | (hdr[23].to_i32 << 8)
            @audio_slot_bytes = hdr[24].to_i32 | (hdr[25].to_i32 << 8) | (hdr[26].to_i32 << 16) | (hdr[27].to_i32 << 24)
            @pixel_bytes = hdr[28].to_i32 | (hdr[29].to_i32 << 8) | (hdr[30].to_i32 << 16) | (hdr[31].to_i32 << 24)
            @clut_bytes = hdr[32].to_i32 | (hdr[33].to_i32 << 8) | (hdr[34].to_i32 << 16) | (hdr[35].to_i32 << 24)
            @has_audio = (flags & 1) != 0 && @audio_slot_bytes > 0
            @loop_video = loop_opt || ((flags & 2) != 0)
            @finished = @frame_count <= 0
            GC.free(hdr.to_unsafe.as(Void*))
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
              aud_len = @frame_buf[8].to_i32 | (@frame_buf[9].to_i32 << 8) | (@frame_buf[10].to_i32 << 16) | (@frame_buf[11].to_i32 << 24)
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
            @current_frame = 0
            @frame_accum = 0.0_f32
            read_frame_raw(0)
            present_loaded_frame(true)
            true
          end

          def pause : Nil
            @paused = true
            Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
            nil
          end

          def resume : Nil
            @paused = false if @playing && !@finished
            nil
          end

          def stop : Nil
            @playing = false
            @paused = false
            @current_frame = 0
            @frame_accum = 0.0_f32
            Citrine.spu_voice_control(22, 0, 0, 0, 0, 0) if @has_audio
            nil
          end

          def seek_frame(idx : Int32) : Bool
            return false if @tex_handle <= 0 || @frame_count <= 0
            clamped = idx < 0 ? 0 : (idx >= @frame_count ? (@frame_count - 1) : idx)
            @current_frame = clamped
            @frame_accum = 0.0_f32
            @finished = false
            read_frame_raw(clamped)
            present_loaded_frame(false)
            true
          end

          def seek(seconds : Float32) : Bool
            seek_frame((seconds.to_f32 * @fps.to_f32).to_i32)
          end

          def update(dt : Float32 = 0.016667_f32) : Bool
            return false unless @playing && !@paused && !@finished && @frame_count > 0 && @tex_handle > 0
            @frame_accum += dt.to_f32 * @fps.to_f32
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

          def texture : Texture
            Texture.new(@tex_handle, @width, @height)
          end

          def close : Nil
            stop
            if @tex_handle > 0
              Citrine.unload_texture(@tex_handle)
              @tex_handle = 0
            end
            if @frame_buf.size > 16
              GC.free(@frame_buf.to_unsafe.as(Void*))
              @frame_buf = Bytes.new(0)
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
      fn_name.starts_with?("Exception#") ||
        fn_name.starts_with?("DivisionByZeroError#") ||
        fn_name.starts_with?("BitArray#") ||
        fn_name.starts_with?("FileStream#") ||
        fn_name.starts_with?("Texture#") ||
        fn_name.starts_with?("Texture.") ||
        fn_name.starts_with?("Texture::") ||
        fn_name.starts_with?("Font#") ||
        fn_name.starts_with?("Font.") ||
        fn_name.starts_with?("Font::") ||
        fn_name.starts_with?("VideoStream#") ||
        fn_name.starts_with?("VideoStream.") ||
        fn_name.starts_with?("VideoStream::") ||
        fn_name.starts_with?("Set__") ||
        fn_name.starts_with?("Deque__")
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
