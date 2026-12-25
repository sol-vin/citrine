require "./opcode"
require "./bytecode_compiler/types"

module Citrine
  # Canonical encoder and decoder for Citrine-32 Bytecode Containers (`CBC1` / `CBC2`).
  # Shared across `BytecodeCompiler`, `ProgramProfile`, `MipsCompiler`, and `Disassembler`.
  module CbcContainer
    MAGIC_V1 = "CBC1"
    MAGIC_V2 = "CBC2"

    struct FunctionEntry
      property name : String
      property name_idx : UInt32
      property argc : UInt8
      property num_regs : UInt8
      property offset : UInt32
      property count : UInt32

      def initialize(@name, @name_idx, @argc, @num_regs, @offset, @count)
      end
    end

    struct ConstEntry
      property type : ConstType
      property raw_type : UInt8
      property u32_val : UInt32
      property int_val : Int32
      property f32_val : Float32
      property f32_val2 : Float32
      property str_val : String

      def initialize(
        @type : ConstType,
        @raw_type : UInt8,
        @u32_val : UInt32 = 0_u32,
        @int_val : Int32 = 0,
        @f32_val : Float32 = 0.0_f32,
        @f32_val2 : Float32 = 0.0_f32,
        @str_val : String = "",
      )
      end
    end

    class DecodedModule
      getter magic : String
      getter version : UInt16
      getter strings : Array(String)
      getter constants : Array(ConstEntry)
      getter functions : Array(FunctionEntry)
      getter raw_instructions : Array(UInt32)

      def initialize(
        @magic : String,
        @version : UInt16,
        @strings : Array(String),
        @constants : Array(ConstEntry),
        @functions : Array(FunctionEntry),
        @raw_instructions : Array(UInt32),
      )
      end
    end

    def self.encode(
      functions : Array(CompiledFunction),
      constants : Array(ConstValue),
      strings : Array(String),
      magic : String = MAGIC_V2,
      version : UInt16 = 2_u16,
    ) : Bytes
      str_index = Hash(String, Int32).new
      strings.each_with_index { |s, idx| str_index[s] ||= idx }
      functions.each do |fn|
        unless str_index.has_key?(fn.name)
          idx = strings.size
          strings << fn.name
          str_index[fn.name] = idx
        end
      end

      io = IO::Memory.new
      io.write(magic.to_slice)
      io.write_bytes(version, IO::ByteFormat::LittleEndian)
      io.write_bytes(functions.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write_bytes(constants.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write_bytes(strings.size.to_u32, IO::ByteFormat::LittleEndian)

      strings.each do |s|
        b = s.to_slice
        io.write_bytes(b.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write(b)
      end

      constants.each do |c|
        io.write_byte(c.type.value)
        case c.type
        when ConstType::Int32, ConstType::String
          io.write_bytes(c.int_val, IO::ByteFormat::LittleEndian)
        when ConstType::Color
          io.write_bytes(c.uint_val, IO::ByteFormat::LittleEndian)
        when ConstType::Float32
          io.write_bytes(c.float_val, IO::ByteFormat::LittleEndian)
        when ConstType::Vec2
          io.write_bytes(c.float_val, IO::ByteFormat::LittleEndian)
          io.write_bytes(c.float_val2, IO::ByteFormat::LittleEndian)
        when ConstType::Bool
          io.write_byte(c.int_val > 0 ? 1_u8 : 0_u8)
        else
          io.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        end
      end

      current_code_offset = 0_u32
      functions.each do |fn|
        name_idx = str_index[fn.name]
        io.write_bytes(name_idx.to_u32, IO::ByteFormat::LittleEndian)
        io.write_byte(fn.argc)
        io.write_byte(fn.num_registers)
        io.write_bytes(current_code_offset, IO::ByteFormat::LittleEndian)
        io.write_bytes(fn.instructions.size.to_u32, IO::ByteFormat::LittleEndian)
        current_code_offset += fn.instructions.size.to_u32
      end

      functions.each do |fn|
        fn.instructions.each do |instr|
          io.write_bytes(instr.raw, IO::ByteFormat::LittleEndian)
        end
      end

      io.to_slice
    end

    def self.decode(bytes : Bytes?) : DecodedModule?
      return nil unless bytes && bytes.size >= 20
      magic = String.new(bytes[0, 4])
      return nil unless magic == MAGIC_V1 || magic == MAGIC_V2

      io = IO::Memory.new(bytes)
      io.read_string(4)
      version = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)
      num_fns = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      num_consts = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      num_strings = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

      strings = Array(String).new(num_strings)
      num_strings.times do
        len = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        strings << io.read_string(len)
      end

      constants = Array(ConstEntry).new(num_consts)
      float_buf = Bytes.new(4)
      num_consts.times do
        raw_t = io.read_byte || 0_u8
        ctype = ConstType.from_value?(raw_t) || ConstType::Nil
        case ctype
        when ConstType::Int32
          iv = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
          constants << ConstEntry.new(ctype, raw_t, u32_val: (iv.to_i64 & 0xFFFFFFFF_i64).to_u32, int_val: iv)
        when ConstType::Color
          uv = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          constants << ConstEntry.new(ctype, raw_t, u32_val: uv, int_val: uv.to_i32!)
        when ConstType::String
          s_idx = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
          s_val = (s_idx >= 0 && s_idx < strings.size) ? strings[s_idx] : ""
          constants << ConstEntry.new(ctype, raw_t, u32_val: s_idx.to_u32!, int_val: s_idx, str_val: s_val)
        when ConstType::Float32
          fv = io.read_bytes(Float32, IO::ByteFormat::LittleEndian)
          IO::ByteFormat::LittleEndian.encode(fv, float_buf)
          uv = IO::ByteFormat::LittleEndian.decode(UInt32, float_buf)
          constants << ConstEntry.new(ctype, raw_t, u32_val: uv, f32_val: fv)
        when ConstType::Vec2
          fx = io.read_bytes(Float32, IO::ByteFormat::LittleEndian)
          fy = io.read_bytes(Float32, IO::ByteFormat::LittleEndian)
          IO::ByteFormat::LittleEndian.encode(fx, float_buf)
          uv = IO::ByteFormat::LittleEndian.decode(UInt32, float_buf)
          constants << ConstEntry.new(ctype, raw_t, u32_val: uv, f32_val: fx, f32_val2: fy)
        when ConstType::Bool
          bv = io.read_byte || 0_u8
          constants << ConstEntry.new(ctype, raw_t, u32_val: bv.to_u32, int_val: bv.to_i32)
        else
          uv = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
          constants << ConstEntry.new(ctype, raw_t, u32_val: uv, int_val: uv.to_i32!)
        end
      end

      functions = Array(FunctionEntry).new(num_fns)
      num_fns.times do |idx|
        n_idx = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        argc = io.read_byte || 0_u8
        num_regs = io.read_byte || 0_u8
        off = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        cnt = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
        fname = strings[n_idx]? || "fn_#{idx}"
        functions << FunctionEntry.new(fname, n_idx, argc, num_regs, off, cnt)
      end

      total_words = (bytes.size - io.pos) // 4
      raw_instructions = Array(UInt32).new(Math.max(total_words, 0))
      total_words.times do
        raw_instructions << io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      end

      DecodedModule.new(magic, version, strings, constants, functions, raw_instructions)
    end
  end
end
