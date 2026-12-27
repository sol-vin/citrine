# Non-Repeating RTC-Seeded Fisher-Yates Shuffled Playlist Deck
# Ensures unattended 3-minute showcase runs play every example in a fresh random order
# without ever repeating the same example back-to-back across deck reshuffles, while
# minting a distinct multi-source hardware seed on every single overlay load!

require "citrine"
require "citrine/rng"
require "./config"

module AdvMenu
  class PlaylistDeck
    getter shuffle_enabled : Bool
    getter deck_generation : Int32
    getter last_played_idx : Int32
    getter initial_seed : UInt32

    @deck : Pointer(Int32)
    @cursor : Int32
    @loads_minted : UInt32
    @rng : Citrine::RNG::PRNG
    @freed : Bool

    def initialize
      hw_seed = Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(1) ^ Citrine.cpu_cycles
      hw_seed = 0xC172ADE0_u32 if hw_seed == 0_u32
      @initial_seed = hw_seed
      @rng = Citrine::RNG::PRNG.new(hw_seed)

      @deck = Pointer(Int32).malloc(Config::NUM_EXAMPLES, 0)
      i = 0
      while i < Config::NUM_EXAMPLES
        @deck[i] = i
        i += 1
      end

      @shuffle_enabled = true
      @deck_generation = 0
      @last_played_idx = -1
      @cursor = 0
      @loads_minted = 0_u32
      @freed = false

      reshuffle_deck
    end

    def toggle_shuffle
      @shuffle_enabled = !@shuffle_enabled
      if @shuffle_enabled
        reshuffle_deck
      else
        i = 0
        while i < Config::NUM_EXAMPLES
          @deck[i] = i
          i += 1
        end
        @cursor = @last_played_idx >= 0 ? ((@last_played_idx + 1) % Config::NUM_EXAMPLES) : 0
      end
    end

    def reshuffle_deck
      # Stir live hardware cycle & RTC jitter into PRNG before Fisher-Yates shuffle!
      jitter = Citrine.cpu_cycles ^ Citrine.rtc_seed(0)
      steps = ((jitter & 7_u32) + 1_u32).to_i32
      s = 0
      while s < steps
        @rng.next_u32
        s += 1
      end

      i = 0
      while i < Config::NUM_EXAMPLES
        @deck[i] = i
        i += 1
      end

      if @shuffle_enabled
        i = Config::NUM_EXAMPLES - 1
        while i > 0
          j = @rng.next_int(0, i)
          tmp = @deck[i]
          @deck[i] = @deck[j]
          @deck[j] = tmp
          i -= 1
        end

        # Guarantee no immediate back-to-back repeat across deck boundary!
        if @last_played_idx >= 0 && @deck[0] == @last_played_idx && Config::NUM_EXAMPLES > 1
          swap_i = 1 + @rng.next_int(0, Config::NUM_EXAMPLES - 2)
          tmp = @deck[0]
          @deck[0] = @deck[swap_i]
          @deck[swap_i] = tmp
        end
      end

      @cursor = 0
      @deck_generation += 1
    end

    # Peek at the next scheduled example index (`0..7`) without advancing
    def peek_next_index : Int32
      if @cursor >= Config::NUM_EXAMPLES
        0
      else
        @deck[@cursor]
      end
    end

    # Pulls the next example index (`0..7`) from the deck (reshuffling automatically when exhausted)
    def draw_next_index : Int32
      if @cursor >= Config::NUM_EXAMPLES
        reshuffle_deck
      end
      idx = @deck[@cursor]
      @cursor += 1
      @last_played_idx = idx
      idx
    end

    # Steps backward or forward manually (`delta = -1` for L1, `+1` for R1)
    def step_manual(current_idx : Int32, delta : Int32) : Int32
      if @shuffle_enabled && delta > 0
        draw_next_index
      else
        nxt = (current_idx + delta + Config::NUM_EXAMPLES) % Config::NUM_EXAMPLES
        @last_played_idx = nxt
        nxt
      end
    end

    def record_manual_pick(idx : Int32)
      @last_played_idx = idx
      # If picked item matches current deck cursor, advance cursor past it so next auto-advance is distinct
      if @cursor < Config::NUM_EXAMPLES && @deck[@cursor] == idx
        @cursor += 1
      end
    end

    # Mints a fresh non-zero 32-bit entropy seed combining PRNG, Secure pool, RTC, & COP0 Count
    def mint_fresh_demo_seed : UInt32
      @loads_minted &+= 1_u32
      s = @rng.next_u32 ^ Citrine::RNG::Secure.next_u32 ^ Citrine.rtc_seed(0) ^
          Citrine.cpu_cycles ^ (@loads_minted &* 0x9E3779B9_u32)
      s == 0_u32 ? 0xC1725EED_u32 : s
    end

    def free
      return if @freed
      @freed = true
      @deck.free
    end
  end
end
