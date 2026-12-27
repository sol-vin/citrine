require "./spec_helper"
require "../src/citrine/spec/ps2_spec"

describe "Citrine SDK Developer-Experience (DX) Ergonomics" do
  it "compiles typed OverlayScene(State) + Citrine.export_overlay + FS + System + UI + SoundGroup without raw pointers" do
    overlay_src = <<-CR
      require "citrine"
      require "citrine/overlay"
      require "citrine/fs"
      require "citrine/system"
      require "citrine/ui"
      require "citrine/audio"

      class SharedGameState
        property score : Int32
        property player_pos : Vector3

        def initialize
          @score = 10
          @player_pos = Vector3.new(1.0_f32, 2.0_f32, 3.0_f32)
        end
      end

      struct EnemyActor
        property hp : Int32
        property pos : Vector3

        def initialize(@hp : Int32, @pos : Vector3)
        end
      end

      class DemoRoom < Citrine::OverlayScene(SharedGameState)
        @enemies : Array(EnemyActor)
        @grid : Citrine::UI::FocusGrid
        @sfx : Citrine::Audio::SoundGroup
        @rng : Random

        def initialize(state : SharedGameState)
          super(state)
          @enemies = [] of EnemyActor
          @grid = Citrine::UI::FocusGrid.new(3, 4, true)
          @sfx = Citrine::Audio::SoundGroup.new(Citrine::Audio::Bus::Voice)
          @rng = Random.new(42)
        end

        def enter
          @enemies << EnemyActor.new(100, Vector3.new(0.0_f32, 1.0_f32, 0.0_f32))
          @state.score += 5
        end

        def update(dt : Float32)
          @grid.update(dt)
          @enemies[0].hp -= 1
          if Citrine::Input.confirm_pressed?
            dur = @sfx.play_random
            @state.score += dur.to_i32
          end
        end

        def draw
          sheet = SpriteSheet.new(Texture.new(0, 64, 32), 2, 1)
          sheet.draw(0, 16, 16)
          fnt = Font.default
          fnt.draw_centered("SCORE \#{@state.score}", 320, 24, 16, Color::White, true)
          fnt.draw_aligned("HEAP \#{Citrine::System.live_heap_kb}KB", 620, 24, 16, Color::Yellow, TextAlign::Right)
          Citrine.draw_circle(320, 224, 24, Color::Cyan)
        end
      end

      Citrine.export_overlay(DemoRoom, SharedGameState)
    CR

    parser = Citrine::DslParser.new("demo_room.cr")
    prog = parser.parse(overlay_src)
    compiler = Citrine::BytecodeCompiler.new("demo_room.cr")
    bytes = compiler.compile(prog)
    bytes.size.should be > 64
    compiler.function_indices.has_key?("__ovl_init").should be_true
    compiler.function_indices.has_key?("__ovl_step").should be_true
    compiler.function_indices.has_key?("__ovl_draw").should be_true
    compiler.function_indices.has_key?("__ovl_shutdown").should be_true
  end

  it "executes value-struct promotion, copy isolation, Array(Struct) mutation, Random, Array#sample, BinaryReader, and draw_circle on PS2" do
    tc = Citrine::Spec::Ps2TestCase.new("dx_ergonomics_hw_test")
    tc.source(<<-CR
      require "citrine"
      require "citrine/fs"
      require "citrine/system"

      struct Actor
        property hp : Int32
        property speed : Float32

        def initialize(@hp : Int32, @speed : Float32)
        end
      end

      class WorldHolder
        property hero : Actor
        property squad : Array(Actor)

        def initialize
          @hero = Actor.new(50, 2.5_f32)
          @squad = [] of Actor
          @squad << Actor.new(10, 1.0_f32)
          @squad << Actor.new(20, 3.0_f32)
        end
      end

      module ModNS
        struct FlaggedProp
          property visible : Bool
          property alpha : Int32

          def initialize(@visible : Bool, @alpha : Int32)
          end
        end

        class PropBank
          property items : Array(FlaggedProp)

          def initialize
            @items = [] of FlaggedProp
            @items << FlaggedProp.new(true, 255)
          end

          def hide_first!
            @items[0].visible = false
            @items[0].alpha = 64
          end
        end
      end

      Test.init("dx_ergonomics_hw_test")

      w = WorldHolder.new
      clone_a = w.hero
      clone_a.hp = 999
      Test.assert_equal(50, w.hero.hp, "struct copy isolation on field read")
      Test.assert_equal(999, clone_a.hp, "mutated local struct copy")

      w.squad[0].hp += 7
      w.squad[1].speed += 0.5_f32
      Test.assert_equal(17, w.squad[0].hp, "in-place Array(Struct) int field op-assign mutation")

      w.squad[0].hp = 42
      Test.assert_equal(42, w.squad[0].hp, "in-place Array(Struct) plain setter writeback")

      bank = ModNS::PropBank.new
      bank.hide_first!
      Test.assert(!bank.items[0].visible, "namespaced Array(Struct) bool setter writeback")
      Test.assert_equal(64, bank.items[0].alpha, "namespaced Array(Struct) int setter writeback")

      elem_copy = w.squad[0]
      elem_copy.hp = 123
      Test.assert_equal(42, w.squad[0].hp, "Array(Struct) element read copy isolation")

      rng = Random.new(1337)
      r0 = rng.next_int(10, 20)
      rf = rng.next_float
      ri = rng.rand(100)
      Test.assert(r0 >= 10 && r0 <= 20, "Random#next_int bounds")
      Test.assert(rf >= 0.0_f32 && rf < 1.0_f32, "Random#next_float bounds")
      Test.assert(ri >= 0 && ri < 100, "Random#rand(max) bounds")

      nums = [11, 22, 33, 44]
      picked = nums.sample(rng)
      Test.assert(picked == 11 || picked == 22 || picked == 33 || picked == 44, "Array#sample(rng)")

      buf = Bytes.new(8)
      buf[0] = 67_u8 # 'C'
      buf[1] = 83_u8 # 'S'
      buf[2] = 69_u8 # 'E'
      buf[3] = 81_u8 # 'Q'
      buf[4] = 0x34_u8
      buf[5] = 0x12_u8
      buf[6] = 0x00_u8
      buf[7] = 0x00_u8
      br = Citrine::BinaryReader.new(buf)
      Test.assert(br.magic?("CSEQ"), "BinaryReader#magic?")
      Test.assert_equal(0x1234, br.i32_at(1), "BinaryReader#i32_at")

      br_open = Citrine::BinaryReader.open("/nonexistent.cseq")
      Test.assert_equal(0, br_open.size, "BinaryReader.open return type inference and #size dispatch")
      Test.assert(!br_open.magic?("CSEQ"), "BinaryReader.open #magic? dispatch")

      Test.assert(Citrine::System.live_heap_bytes > 0, "System.live_heap_bytes")
      Test.assert(Citrine::System.vram_free_blocks > 0, "System.vram_free_blocks")

      Citrine.begin_drawing
      Citrine.clear_background(Color::Black)
      Citrine.draw_circle(320, 224, 32, Color::Cyan)
      Citrine.draw_circle(160, 120, 18.5_f32, Color.new(255_u8, 128_u8, 64_u8, 180_u8))
      Citrine.draw_line(12.5_f32, 14.25_f32, 48.75_f32, 30.5_f32, Color::Yellow)
      Citrine.draw_quad(20.5_f32, 20.5_f32, 40.5_f32, 20.5_f32, 40.5_f32, 40.5_f32, 20.5_f32, 40.5_f32, Color::Green)
      Citrine.end_drawing

      Test.close
    CR
    )

    result = tc.boot_pcsx2(timeout: 15.seconds)
    result.should_boot_cleanly
    result.should_preserve_spram
    result.failed_assertions.should be_empty
    result.close_status.should eq(:passed)
  end
end
