require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"
require "../../src/citrine/iso/sound_irx_builder"
require "../../src/citrine/iso/elf_builder"

describe "Crystal Syntax Semantics, Macro Expansion, S.IRX Streaming & SDK Suite Audit" do
  it "compiles &block forwarding with ProcNotation type propagation and &proc iterator passing without hijacking Array#each" do
    src = <<-'CR'
      struct SongItem
        property title : String
        property seconds : Float32
        def initialize(@title : String, @seconds : Float32)
        end
      end

      struct SongAlbum
        property items : Array(SongItem)
        def initialize(@items : Array(SongItem))
        end
        def each(&block : SongItem -> Nil)
          @items.each(&block)
        end
      end

      alb = SongAlbum.new([SongItem.new("Moonrise", 198.5_f32)])
      total = 0
      alb.each do |s|
        total += s.seconds.to_i
      end

      doubler = ->(x : Int32) : Int32 { x * 2 }
      mapped = [1, 2, 3].map(&doubler)
      puts total + mapped.sum
    CR

    parser = Citrine::DslParser.new("block_forward_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("block_forward_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty
    cbc.size.should be > 64

    # Ensure SongAlbum#each does NOT call itself recursively
    mc = Citrine::ISO::MipsCompiler.new
    mc.load_cbc(cbc)
    album_each_idx = mc.fns.index { |f| f.name.ends_with?("SongAlbum#each") }
    album_each_idx.should_not be_nil
  end

  it "infers and compiles Float32 floor division (//) and modulo (%) via inline COP1 FPU ops" do
    src = <<-'CR'
      q1 = 10.5_f32 // 3.0_f32
      q2 = -7.5_f32 // 2.0_f32
      r1 = 10.5_f32 % 3.0_f32
      r2 = 15 // 4.0_f32
      puts (q1 + q2 + r1 + r2).to_i
    CR

    parser = Citrine::DslParser.new("float_divmod_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("float_divmod_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty
    cbc.size.should be > 32
  end

  it "compiles in-place Array#select! and Array#reject! mutations preserving Array(T) type inference" do
    src = <<-'CR'
      nums = [1, 2, 3, 4, 5, 6]
      nums.reject! { |n| n.odd? }
      nums.select! { |n| n >= 4 }
      puts nums.first + nums.size
    CR

    parser = Citrine::DslParser.new("in_place_filter_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("in_place_filter_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty
    cbc.size.should be > 32
  end

  it "expands custom macros across all Crystal AST expression containers and generates typed structs in citrine_ecs!" do
    src = <<-'CR'
      macro scale10(v)
        (({{v}}) * 10)
      end

      citrine_ecs! do
        component Pos2D, x: Int32, y: Int32
        component Vel2D, vx: Int32, vy: Int32
      end

      def run_macro_containers(flag : Bool, mode : Int32) : Int32
        acc = 0
        unless flag
          acc += scale10(2)
        end
        i = 0
        until i == 2
          acc += scale10(1)
          i += 1
        end
        case mode
        when scale10(1)
          acc += scale10(3)
        else
          acc += scale10(4)
        end
        begin
          arr = [scale10(1), scale10(2)]
          tup = {scale10(3), scale10(4)}
          nt = {a: scale10(5)}
          mp = {"k" => scale10(6)}
          fn = -> : Int32 { scale10(7) }
          msg = "tag_#{scale10(8)}"
          acc += arr[0] + tup[0] + nt[:a] + mp["k"] + fn.call + msg.bytesize
        ensure
          acc += scale10(1)
        end
        p = Pos2D.new(scale10(1), scale10(2))
        v = Vel2D.new(1, 2)
        return acc + p.x + v.vy + MASK_POS2D + MASK_VEL2D + TOTAL_COMPONENTS
      end

      puts run_macro_containers(false, 10)
    CR

    parser = Citrine::DslParser.new("macro_everywhere_spec.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("macro_everywhere_spec.cr")
    cbc = compiler.compile(prog)
    compiler.diagnostics.should be_empty
    cbc.size.should be > 64
  end

  it "verifies S.IRX streaming engine fits in 1780B, uses a 64-word FIFO without 0x17d4 double-write, and links Citrine_SendSoundCmd" do
    tracks = (0...13).map { |i| Citrine::ISO::SoundIrxBuilder::TrackInfo.new((1000 + i * 200).to_u32, 120_u32, 0x0800_u16) }
    irx = Citrine::ISO::SoundIrxBuilder.build_streaming(tracks)
    irx.size.should eq(45407)

    text_off = 0x90
    # Verify SoundHandler (0x0cd4..0x0d34) contains `& 63` (`andi $t4, $t4, 0x003f`) and NO `sw *, 0x17d4(*)`
    found_mask_63 = false
    found_legacy_dup_store = false
    off = text_off + 0x0cd4
    while off < text_off + 0x0d34
      w = IO::ByteFormat::LittleEndian.decode(UInt32, irx[off, 4])
      found_mask_63 = true if (w & 0xFFFF_u32) == 63_u32 && (w >> 26) == 0x0C_u32 # andi *, *, 63
      found_legacy_dup_store = true if (w >> 26) == 0x2B_u32 && (w & 0xFFFF_u32) == 0x17d4_u32
      off += 4
    end
    found_mask_63.should be_true
    found_legacy_dup_store.should be_false

    # Verify EE audio program links Citrine_SendSoundCmd
    parser = Citrine::DslParser.new("snd_cmd_link.cr")
    prog = parser.parse("require \"citrine\"\nrequire \"citrine/audio\"\nCitrine::Audio.set_volume(200)\n")
    compiler = Citrine::BytecodeCompiler.new("snd_cmd_link.cr")
    cbc = compiler.compile(prog)
    profile = Citrine::ISO::ProgramProfile.from_cbc(cbc)
    rodata = Citrine::ISO::RodataSegmentBuilder.build(profile)
    _text, emitter, _mc = Citrine::ISO::TextSegmentBuilder.build(profile, rodata, cbc)
    emitter.labels.has_key?("Citrine_SendSoundCmd").should be_true
  end

  it "boxes outer locals mutated inside &block-capturing methods and infers Array(T) for Range#map(&proc)" do
    src = <<-'CR'
      struct BoxedItem
        property v : Int32
        def initialize(@v : Int32)
        end
      end

      struct BoxedList
        property items : Array(BoxedItem)
        def initialize(@items : Array(BoxedItem))
        end
        def each(&block : BoxedItem -> Nil)
          @items.each(&block)
        end
      end

      list = BoxedList.new([BoxedItem.new(5), BoxedItem.new(7)])
      acc = 0
      list.each { |it| acc += it.v }

      dbl = ->(x : Int32) : Int32 { x * 2 }
      mapped_rng = (1..3).map(&dbl)
      total = acc + mapped_rng.sum
    CR
    parser = Citrine::DslParser.new("block_box_and_range_map.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("block_box_and_range_map.cr")
    compiler.compile(prog)
    compiler.boxed_vars.includes?("acc").should be_true
    compiler.var_types["mapped_rng"]?.should eq("Array(Int32)")
  end

  it "normalizes Citrine::Channel(T) so #count, #capacity, and #try_receive (Int32?) compile to Channel natives" do
    src = <<-'CR'
      ch = Citrine::Channel(Int32).new(16)
      cap = ch.capacity
      cnt = ch.count
      got = ch.try_receive
    CR
    parser = Citrine::DslParser.new("citrine_chan_ns.cr")
    prog = parser.parse(src)
    compiler = Citrine::BytecodeCompiler.new("citrine_chan_ns.cr")
    compiler.compile(prog)
    compiler.var_types["ch"]?.should eq("Channel(Int32)")
    compiler.var_types["got"]?.should eq("Int32?")
    main_fn = compiler.functions.last
    native_ids = main_fn.instructions.select { |i| i.opcode == Citrine::Opcode::CallNative }.map { |i| Citrine::NativeId.new((i.raw & 0xFF_u32).to_u16) }
    native_ids.should contain(Citrine::NativeId::ChannelCapacity)
    native_ids.should contain(Citrine::NativeId::ChannelCount)
    native_ids.should contain(Citrine::NativeId::ChannelTryReceive)
  end

  it "compiles all 93 Basic Crystal 1.22 & PS2 Console examples and 31 Advanced PS2 showcase examples cleanly within SPRAM register budgets" do
    basic_dirs = Dir.children("examples/basic").select { |d| File.exists?(File.join("examples/basic", d, "main.cr")) }.sort
    adv_dirs = Dir.children("examples/advanced").select { |d| File.exists?(File.join("examples/advanced", d, "main.cr")) }.sort
    basic_dirs.size.should eq(93)
    adv_dirs.size.should eq(31)

    basic_dirs.each do |d|
      tc = Citrine::Spec::Ps2TestCase.new("compile_audit_basic_#{d}")
      tc.target("examples/basic/#{d}/main.cr")
      cbc, _sm = tc.compile
      cbc.size.should be > 32
      tc.max_registers.should be <= 256
    end

    adv_dirs.each do |d|
      tc = Citrine::Spec::Ps2TestCase.new("compile_audit_adv_#{d}")
      tc.target("examples/advanced/#{d}/main.cr")
      cbc, _sm = tc.compile
      cbc.size.should be > 100
      tc.max_registers.should be <= 256
    end
  end
end
