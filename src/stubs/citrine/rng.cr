# Citrine Random Number Generation Suite
# Deterministic PRNG (XorShift64* / PCG), Gaussian Distribution (Box-Muller & Irwin-Hall), and Coherent Perlin Gradient Noise

require "./rng/secure"

module Citrine
  # Pseudo-random number generators, continuous probability distributions,
  # and coherent multidimensional Perlin gradient noise for procedural generation.
  module RNG
    # Fast 32-bit XorShift32* / SplitMix32 pseudo-random number generator offering full-period
    # statistical distribution and native 32-bit register execution on the MIPS R5900.
    class PRNG
      DEFAULT_SEED = 0x748FEA9B_u32

      # Internal 32-bit seed / state register.
      property state : UInt32

      # Creates a new PRNG with optional initial `seed`.
      def initialize(seed : UInt32 = DEFAULT_SEED)
        @state = seed == 0_u32 ? DEFAULT_SEED : seed
      end

      # Reseeds PRNG state from live PS2 hardware entropy pool
      def reseed_from_hardware
        ptr = Pointer(UInt32).new(0x700000E0_u32)
        val = ptr[0]
        if val == 0_u32
          ptr2 = Pointer(UInt32).new(0x70000034_u32)
          val = ptr2[0]
        end
        @state = val == 0_u32 ? DEFAULT_SEED : val
      end

      # Reseeds the generator.
      def seed(s : UInt32)
        @state = s == 0_u32 ? DEFAULT_SEED : s
      end

      # Generates next 32-bit unsigned integer via Marsaglia XorShift32 (13, 17, 5) + Murmur3 mixer.
      def next_u32 : UInt32
        x = @state
        x = x ^ (x << 13)
        x = x ^ (x >> 17)
        x = x ^ (x << 5)
        @state = x
        z = (x ^ (x >> 16)) &* 0x85EBCA6B_u32
        z = (z ^ (z >> 13)) &* 0xC2B2AE35_u32
        z ^ (z >> 16)
      end

      # Generates next unsigned integer (32-bit value widened to UInt64 on 64-bit hosts).
      def next_u64 : UInt64
        next_u32.to_u64
      end

      # Generates next integer in range `[min, max]`.
      def next_int(min : Int32, max : Int32) : Int32
        return min if min >= max
        range = max - min + 1
        val = (next_u32 & 0x7FFFFFFF_u32).to_i32 % range
        min + val
      end

      # Generates next integer in range `[0, max]`.
      def next_int_to(max : Int32) : Int32
        next_int(0, max)
      end

      # Generates next single-precision float in range `[0.0, 1.0)`.
      def next_float : Float32
        (next_u32 & 0x00FFFFFF_u32).to_f32 / 16777216.0_f32
      end

      # Generates next boolean with 50% probability.
      def next_bool : Bool
        (next_u32 & 1_u32) == 1_u32
      end

      # Generates next integer in range `[min, max]`.
      def rand(min : Int32, max : Int32) : Int32
        next_int(min, max)
      end
    end

    # Gaussian / normal distribution generator using the 12-sample Irwin-Hall
    # Central Limit Theorem approximation for efficient, smooth bell curves on PS2 hardware.
    class Gaussian
      # Underlying uniform PRNG stream.
      property rng : PRNG

      # Creates a Gaussian distribution generator with backing PRNG.
      def initialize(@rng : PRNG = PRNG.new)
      end

      # Generates normally distributed random value with given `mean` and `std_dev`.
      def next(mean : Float32 = 0.0_f32, std_dev : Float32 = 1.0_f32) : Float32
        sum = 0.0_f32
        12.times do
          sum += @rng.next_float
        end
        # sum of 12 uniform(0,1) minus 6 has exact mean 0, variance 1
        z = sum - 6.0_f32
        mean + z * std_dev
      end

      # Global convenience method using shared default Gaussian generator.
      def self.next(mean : Float32 = 0.0_f32, std_dev : Float32 = 1.0_f32) : Float32
        DEFAULT.next(mean, std_dev)
      end

      # Shared default Gaussian generator instance.
      DEFAULT = Gaussian.new
    end

    # Classic coherent Perlin gradient noise generator in 1D, 2D, and 3D,
    # including multi-octave Fractal Brownian Motion (fBm).
    class Perlin
      # Permutation table (0..255 duplicated to 512).
      @@perm = StaticArray(Int32, 512).new(0)
      @@initialized : Bool = false

      # Initializes permutation lookup table.
      def self.init_table
        return if @@initialized
        # Standard Perlin reference permutation
        base = [
          151, 160, 137, 91, 90, 15, 131, 13, 201, 95, 96, 53, 194, 233, 7, 225,
          140, 36, 103, 30, 69, 142, 8, 99, 37, 240, 21, 10, 23, 190, 6, 148,
          247, 120, 234, 75, 0, 26, 197, 62, 94, 252, 219, 203, 117, 35, 11, 32,
          57, 177, 33, 88, 237, 149, 56, 87, 174, 20, 125, 136, 171, 168, 68, 175,
          74, 165, 71, 134, 139, 48, 27, 166, 77, 146, 158, 231, 83, 111, 229, 122,
          60, 211, 133, 230, 220, 105, 92, 41, 55, 46, 245, 40, 244, 102, 143, 54,
          65, 25, 63, 161, 1, 216, 80, 73, 209, 76, 132, 187, 208, 89, 18, 169,
          200, 196, 135, 130, 116, 188, 159, 86, 164, 100, 109, 198, 173, 186, 3, 64,
          52, 217, 226, 250, 124, 123, 5, 202, 38, 147, 118, 126, 255, 82, 85, 212,
          207, 206, 59, 227, 47, 16, 58, 17, 182, 189, 28, 42, 223, 183, 170, 213,
          119, 248, 152, 2, 44, 154, 163, 70, 221, 153, 101, 155, 167, 43, 172, 9,
          129, 22, 39, 253, 19, 98, 108, 110, 79, 113, 224, 232, 178, 185, 112, 104,
          218, 246, 97, 228, 251, 34, 242, 193, 238, 210, 144, 12, 191, 179, 162, 241,
          81, 51, 145, 235, 249, 14, 239, 107, 49, 192, 214, 31, 181, 199, 106, 157,
          184, 84, 204, 176, 115, 121, 50, 45, 127, 4, 150, 254, 138, 236, 205, 93,
          222, 114, 67, 29, 24, 72, 243, 141, 128, 195, 78, 66, 215, 61, 156, 180,
        ]
        256.times do |i|
          val = base[i]
          @@perm[i] = val
          @@perm[256 + i] = val
        end
        @@initialized = true
      end

      # Quintic polynomial S-curve fade function: \(6t^5 - 15t^4 + 10t^3\).
      def self.fade(t : Float32) : Float32
        t * t * t * (t * (t * 6.0_f32 - 15.0_f32) + 10.0_f32)
      end

      # Linear interpolation helper.
      def self.lerp(a : Float32, b : Float32, t : Float32) : Float32
        a + t * (b - a)
      end

      # Gradient dot product hash calculation.
      def self.grad(hash : Int32, x : Float32, y : Float32, z : Float32) : Float32
        h = hash & 15
        u = h < 8 ? x : y
        v = h < 4 ? y : (h == 12 || h == 14 ? x : z)
        ((h & 1) == 0 ? u : -u) + ((h & 2) == 0 ? v : -v)
      end

      # Computes continuous 1D/2D/3D Perlin noise at coordinate `(x, y, z)`.
      def self.noise(x : Float32, y : Float32 = 0.0_f32, z : Float32 = 0.0_f32) : Float32
        init_table

        xi = x.to_i & 255
        yi = y.to_i & 255
        zi = z.to_i & 255

        xf = x - x.to_i.to_f32
        yf = y - y.to_i.to_f32
        zf = z - z.to_i.to_f32

        u = fade(xf)
        v = fade(yf)
        w = fade(zf)

        aaa = @@perm[@@perm[@@perm[xi] + yi] + zi]
        aba = @@perm[@@perm[@@perm[xi] + yi + 1] + zi]
        aab = @@perm[@@perm[@@perm[xi] + yi] + zi + 1]
        abb = @@perm[@@perm[@@perm[xi] + yi + 1] + zi + 1]
        baa = @@perm[@@perm[@@perm[xi + 1] + yi] + zi]
        bba = @@perm[@@perm[@@perm[xi + 1] + yi + 1] + zi]
        bab = @@perm[@@perm[@@perm[xi + 1] + yi] + zi + 1]
        bbb = @@perm[@@perm[@@perm[xi + 1] + yi + 1] + zi + 1]

        x1 = lerp(grad(aaa, xf, yf, zf), grad(baa, xf - 1.0_f32, yf, zf), u)
        x2 = lerp(grad(aba, xf, yf - 1.0_f32, zf), grad(bba, xf - 1.0_f32, yf - 1.0_f32, zf), u)
        y1 = lerp(x1, x2, v)

        x3 = lerp(grad(aab, xf, yf, zf - 1.0_f32), grad(bab, xf - 1.0_f32, yf, zf - 1.0_f32), u)
        x4 = lerp(grad(abb, xf, yf - 1.0_f32, zf - 1.0_f32), grad(bbb, xf - 1.0_f32, yf - 1.0_f32, zf - 1.0_f32), u)
        y2 = lerp(x3, x4, v)

        lerp(y1, y2, w)
      end

      # Computes multi-octave Fractal Brownian Motion (fBm) noise at `(x, y)`.
      #
      # Parameters:
      # - `x`, `y`: Sampling coordinates.
      # - `octaves`: Detail passes (default: 4).
      # - `persistence`: Amplitude decay per octave (default: 0.5).
      # - `lacunarity`: Frequency multiplier per octave (default: 2.0).
      def self.fractal(
        x : Float32,
        y : Float32,
        octaves : Int32 = 4,
        persistence : Float32 = 0.5_f32,
        lacunarity : Float32 = 2.0_f32,
      ) : Float32
        total = 0.0_f32
        frequency = 1.0_f32
        amplitude = 1.0_f32
        max_value = 0.0_f32

        octaves.times do
          total += noise(x * frequency, y * frequency) * amplitude
          max_value += amplitude
          amplitude *= persistence
          frequency *= lacunarity
        end

        total / max_value
      end
    end

    # Shared default PRNG stream for module-level convenience calls.
    GLOBAL_PRNG = PRNG.new(PRNG::DEFAULT_SEED)

    # Returns pseudo-random float in `[0.0, 1.0)`.
    def self.rand_float : Float32
      if GLOBAL_PRNG.state == PRNG::DEFAULT_SEED
        GLOBAL_PRNG.reseed_from_hardware
      end
      GLOBAL_PRNG.next_float
    end

    # Returns pseudo-random integer in `[0, max]`.
    def self.rand_int(max : Int32) : Int32
      Secure.next_int(0, max)
    end

    # Returns pseudo-random integer in range `[min, max]`.
    def self.rand(min : Int32, max : Int32) : Int32
      Secure.next_int(min, max)
    end

    # Returns normally distributed float with given `mean` and `std_dev`.
    def self.gaussian(mean : Float32 = 0.0_f32, std_dev : Float32 = 1.0_f32) : Float32
      Gaussian.next(mean, std_dev)
    end

    # Samples 1D/2D/3D Perlin gradient noise at `(x, y, z)`.
    def self.perlin(x : Float32, y : Float32 = 0.0_f32, z : Float32 = 0.0_f32) : Float32
      Perlin.noise(x, y, z)
    end
  end

  # Module-level convenience method returning non-negative 31-bit hardware-seeded random integer.
  def self.rand : Int32
    (RNG::Secure.next_u32 & 0x7FFF_FFFF_u32).to_i32
  end

  # Module-level convenience method returning random integer in `[0, max)`.
  def self.rand(max : Int32) : Int32
    return 0 if max <= 1
    RNG::Secure.next_int(0, max - 1)
  end

  # Module-level convenience method returning random integer `[min, max]`.
  def self.rand(min : Int32, max : Int32) : Int32
    RNG::Secure.next_int(min, max)
  end

  # Module-level convenience method returning random float `[0.0, 1.0)`.
  def self.rand_float : Float32
    RNG::Secure.next_float
  end

  # Module-level convenience method returning random boolean.
  def self.rand_bool : Bool
    (RNG::Secure.next_u32 & 1_u32) == 1_u32
  end
end
