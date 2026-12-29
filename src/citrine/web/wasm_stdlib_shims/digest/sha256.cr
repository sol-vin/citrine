require "digest/digest"

{% if flag?(:without_openssl) %}
  class Digest::SHA256 < ::Digest
    extend ::Digest::ClassMethods

    K = StaticArray[
      0x428a2f98_u32, 0x71374491_u32, 0xb5c0fbcf_u32, 0xe9b5dba5_u32,
      0x3956c25b_u32, 0x59f111f1_u32, 0x923f82a4_u32, 0xab1c5ed5_u32,
      0xd807aa98_u32, 0x12835b01_u32, 0x243185be_u32, 0x550c7dc3_u32,
      0x72be5d74_u32, 0x80deb1fe_u32, 0x9bdc06a7_u32, 0xc19bf174_u32,
      0xe49b69c1_u32, 0xefbe4786_u32, 0x0fc19dc6_u32, 0x240ca1cc_u32,
      0x2de92c6f_u32, 0x4a7484aa_u32, 0x5cb0a9dc_u32, 0x76f988da_u32,
      0x983e5152_u32, 0xa831c66d_u32, 0xb00327c8_u32, 0xbf597fc7_u32,
      0xc6e00bf3_u32, 0xd5a79147_u32, 0x06ca6351_u32, 0x14292967_u32,
      0x27b70a85_u32, 0x2e1b2138_u32, 0x4d2c6dfc_u32, 0x53380d13_u32,
      0x650a7354_u32, 0x766a0abb_u32, 0x81c2c92e_u32, 0x92722c85_u32,
      0xa2bfe8a1_u32, 0xa81a664b_u32, 0xc24b8b70_u32, 0xc76c51a3_u32,
      0xd192e819_u32, 0xd6990624_u32, 0xf40e3585_u32, 0x106aa070_u32,
      0x19a4c116_u32, 0x1e376c08_u32, 0x2748774c_u32, 0x34b0bcb5_u32,
      0x391c0cb3_u32, 0x4ed8aa4a_u32, 0x5b9cca4f_u32, 0x682e6ff3_u32,
      0x748f82ee_u32, 0x78a5636f_u32, 0x84c87814_u32, 0x8cc70208_u32,
      0x90befffa_u32, 0xa4506ceb_u32, 0xbef9a3f7_u32, 0xc67178f2_u32,
    ]

    @state = StaticArray(UInt32, 8).new(0_u32)
    @buffer = StaticArray(UInt8, 64).new(0_u8)
    @buffer_len : Int32 = 0
    @total_bytes : UInt64 = 0_u64

    def initialize
      reset_impl
    end

    protected def copy_from(other : SHA256)
      @state = other.@state
      @buffer = other.@buffer
      @buffer_len = other.@buffer_len
      @total_bytes = other.@total_bytes
      @finished = other.@finished
    end

    def dup : SHA256
      c = SHA256.new
      c.copy_from(self)
      c
    end

    def digest_size : Int32
      32
    end

    private def reset_impl : Nil
      @state[0] = 0x6a09e667_u32
      @state[1] = 0xbb67ae85_u32
      @state[2] = 0x3c6ef372_u32
      @state[3] = 0xa54ff53a_u32
      @state[4] = 0x510e527f_u32
      @state[5] = 0x9b05688c_u32
      @state[6] = 0x1f83d9ab_u32
      @state[7] = 0x5be0cd19_u32
      @buffer_len = 0
      @total_bytes = 0_u64
    end

    private def update_impl(data : Bytes) : Nil
      return if data.empty?
      @total_bytes &+= data.size.to_u64
      idx = 0
      len = data.size

      if @buffer_len > 0
        take = Math.min(64 - @buffer_len, len)
        data[0, take].copy_to(@buffer.to_slice + @buffer_len)
        @buffer_len += take
        idx += take
        if @buffer_len == 64
          compress(@buffer.to_unsafe)
          @buffer_len = 0
        end
      end

      while idx + 64 <= len
        compress(data.to_unsafe + idx)
        idx += 64
      end

      rem = len - idx
      if rem > 0
        data[idx, rem].copy_to(@buffer.to_slice)
        @buffer_len = rem
      end
    end

    private def final_impl(dst : Bytes) : Nil
      bit_len = @total_bytes &* 8_u64
      @buffer[@buffer_len] = 0x80_u8
      @buffer_len += 1

      if @buffer_len > 56
        while @buffer_len < 64
          @buffer[@buffer_len] = 0_u8
          @buffer_len += 1
        end
        compress(@buffer.to_unsafe)
        @buffer_len = 0
      end

      while @buffer_len < 56
        @buffer[@buffer_len] = 0_u8
        @buffer_len += 1
      end

      8.times do |i|
        @buffer[56 + i] = ((bit_len >> (56 - i * 8)) & 0xff_u64).to_u8
      end
      compress(@buffer.to_unsafe)
      @buffer_len = 0

      8.times do |i|
        v = @state[i]
        base = i * 4
        dst[base] = ((v >> 24) & 0xff_u32).to_u8
        dst[base + 1] = ((v >> 16) & 0xff_u32).to_u8
        dst[base + 2] = ((v >> 8) & 0xff_u32).to_u8
        dst[base + 3] = (v & 0xff_u32).to_u8
      end
    end

    private def compress(block : UInt8*) : Nil
      w = uninitialized UInt32[64]
      16.times do |i|
        off = i * 4
        w[i] = (block[off].to_u32 << 24) |
               (block[off + 1].to_u32 << 16) |
               (block[off + 2].to_u32 << 8) |
               block[off + 3].to_u32
      end

      16.upto(63) do |i|
        s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3)
        s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10)
        w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
      end

      a = @state[0]; b = @state[1]; c = @state[2]; d = @state[3]
      e = @state[4]; f = @state[5]; g = @state[6]; h = @state[7]

      64.times do |i|
        s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25)
        ch = (e & f) ^ ((~e) & g)
        t1 = h &+ s1 &+ ch &+ K[i] &+ w[i]
        s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22)
        maj = (a & b) ^ (a & c) ^ (b & c)
        t2 = s0 &+ maj

        h = g; g = f; f = e; e = d &+ t1
        d = c; c = b; b = a; a = t1 &+ t2
      end

      @state[0] &+= a; @state[1] &+= b; @state[2] &+= c; @state[3] &+= d
      @state[4] &+= e; @state[5] &+= f; @state[6] &+= g; @state[7] &+= h
    end
  end
{% else %}
  require "openssl/digest"

  class Digest::SHA256 < ::OpenSSL::Digest
    extend ClassMethods

    def initialize
      super("SHA256")
    end

    protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
      super("SHA256", ctx)
    end

    def dup
      self.class.new(dup_ctx)
    end
  end
{% end %}
