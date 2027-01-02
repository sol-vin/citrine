require "compiler/crystal/syntax"
require "json"
require "file_utils"
require "../parser/error"

module Citrine
  {% if flag?(:wasm32) %}
    lib LibCitrineWasmCCompiler
      fun citrine_wasm_invoke_c_compiler(
        request_json : LibC::Char*,
        out_obj_ptr : UInt8**,
        out_obj_len : LibC::SizeT*,
        out_err_file : LibC::Char**,
        out_err_line : LibC::Int*,
        out_err_col : LibC::Int*,
        out_diag : LibC::Char**,
      ) : LibC::Int
    end
  {% elsif flag?(:win32) %}
    @[Link("kernel32")]
    lib LibCitrineWin32CC
      fun LoadLibraryW(lpLibFileName : UInt16*) : Void*
      fun GetProcAddress(hModule : Void*, lpProcName : LibC::Char*) : Void*
    end
  {% else %}
    lib LibCitrinePosixDl
      fun dlopen(filename : LibC::Char*, flag : LibC::Int) : Void*
      fun dlsym(handle : Void*, symbol : LibC::Char*) : Void*
      fun dlerror : LibC::Char*
    end
  {% end %}

  # Primitive C-ABI classification for 32-bit MIPS O32 PlayStation 2 Emotion Engine calls.
  enum CAbiPrimKind : UInt8
    Void       =  0
    Bool       =  1
    Int8       =  2
    UInt8      =  3
    Int16      =  4
    UInt16     =  5
    Int32      =  6
    UInt32     =  7
    Int64      =  8
    UInt64     =  9
    Float32    = 10
    Float64    = 11
    Pointer    = 12
    CStructVal = 13
    CString    = 14
    ProcPtr    = 15

    def code : ::String
      case self
      when Void       then "v"
      when Bool       then "b"
      when Int8       then "i8"
      when UInt8      then "u8"
      when Int16      then "i16"
      when UInt16     then "u16"
      when Int32      then "i32"
      when UInt32     then "u32"
      when Int64      then "i64"
      when UInt64     then "u64"
      when Float32    then "f32"
      when Float64    then "f64"
      when Pointer    then "p"
      when CStructVal then "st"
      when CString    then "s"
      when ProcPtr    then "fp"
      else                 "i32"
      end
    end

    def self.from_code(s : ::String) : CAbiPrimKind
      case s
      when "v"   then Void
      when "b"   then Bool
      when "i8"  then Int8
      when "u8"  then UInt8
      when "i16" then Int16
      when "u16" then UInt16
      when "i32" then Int32
      when "u32" then UInt32
      when "i64" then Int64
      when "u64" then UInt64
      when "f32" then Float32
      when "f64" then Float64
      when "p"   then Pointer
      when "st"  then CStructVal
      when "s"   then CString
      when "fp"  then ProcPtr
      else
        s.starts_with?("fp:") ? ProcPtr : Int32
      end
    end

    def float32? : ::Bool
      self == Float32
    end

    def byte_width : ::Int32
      case self
      when Void              then 0
      when Bool, Int8, UInt8 then 1
      when Int16, UInt16     then 2
      when Int64, UInt64,
           Float64 then 8
      else 4
      end
    end

    def natural_align : ::Int32
      w = byte_width
      w <= 0 ? 1 : w
    end
  end

  # `@[Link(...)]` annotation attached to a Crystal `lib` block.
  struct CAbiLinkDirective
    property lib_name : String
    property sources : Array(String)
    property cflags : String
    property ldflags : String
    property lib_short_name : String
    property origin_file : String
    property line_number : Int32
    property column_number : Int32

    def initialize(
      @lib_name : String,
      @sources : Array(String) = [] of String,
      @cflags : String = "",
      @ldflags : String = "",
      @lib_short_name : String = "",
      @origin_file : String = "",
      @line_number : Int32 = 1,
      @column_number : Int32 = 1,
    )
    end
  end

  # Unresolved AST definition of a `lib` `struct` or `union` captured by `DslParser`.
  struct CAbiRawRecordDef
    property lib_name : String
    property short_name : String
    property full_name : String
    property is_union : Bool
    property is_packed : Bool
    property fields : Array(Tuple(String, Crystal::ASTNode))
    property node : Crystal::ASTNode

    def initialize(
      @lib_name : String,
      @short_name : String,
      @full_name : String,
      @is_union : Bool,
      @is_packed : Bool,
      @fields : Array(Tuple(String, Crystal::ASTNode)),
      @node : Crystal::ASTNode,
    )
    end
  end

  # Unresolved external `fun` declaration inside a `lib` block.
  struct CAbiRawFunImport
    property lib_name : String
    property crystal_name : String
    property c_symbol : String
    property args : Array(Crystal::Arg)
    property return_type : Crystal::ASTNode?
    property variadic : Bool
    property node : Crystal::ASTNode

    def initialize(
      @lib_name : String,
      @crystal_name : String,
      @c_symbol : String,
      @args : Array(Crystal::Arg),
      @return_type : Crystal::ASTNode?,
      @variadic : Bool,
      @node : Crystal::ASTNode,
    )
    end
  end

  # Top-level `fun foo = c_foo(...) : Ret ... end` exported from Crystal to C.
  struct CAbiRawFunExport
    property crystal_name : String
    property c_symbol : String
    property args : Array(Crystal::Arg)
    property return_type : Crystal::ASTNode?
    property body : Crystal::ASTNode
    property node : Crystal::ASTNode

    def initialize(
      @crystal_name : String,
      @c_symbol : String,
      @args : Array(Crystal::Arg),
      @return_type : Crystal::ASTNode?,
      @body : Crystal::ASTNode,
      @node : Crystal::ASTNode,
    )
    end
  end

  # External C global variable (`$var_name = real_c_sym : Type`) inside a `lib` block.
  struct CAbiRawExternVar
    property lib_name : String
    property crystal_name : String
    property c_symbol : String
    property type_spec : Crystal::ASTNode
    property node : Crystal::ASTNode

    def initialize(
      @lib_name : String,
      @crystal_name : String,
      @c_symbol : String,
      @type_spec : Crystal::ASTNode,
      @node : Crystal::ASTNode,
    )
    end
  end

  # Computed 32-bit MIPS O32 field layout within a `lib` `struct` or `union`.
  struct CAbiFieldLayout
    property name : String
    property type_name : String
    property byte_offset : Int32
    property byte_size : Int32
    property alignment : Int32
    property prim_kind : CAbiPrimKind
    property is_inline_array : Bool
    property array_elem_type : String
    property array_count : Int32
    property is_nested_record : Bool
    property nested_record_name : String

    def initialize(
      @name : String,
      @type_name : String,
      @byte_offset : Int32,
      @byte_size : Int32,
      @alignment : Int32,
      @prim_kind : CAbiPrimKind,
      @is_inline_array : Bool = false,
      @array_elem_type : String = "",
      @array_count : Int32 = 0,
      @is_nested_record : Bool = false,
      @nested_record_name : String = "",
    )
    end
  end

  # Computed 32-bit MIPS O32 layout for a `lib` `struct` or `union`.
  class CAbiRecordLayout
    property lib_name : String
    property short_name : String
    property full_name : String
    property is_union : Bool
    property is_packed : Bool
    property byte_size : Int32
    property alignment : Int32
    property fields : Array(CAbiFieldLayout)
    property field_map : Hash(String, CAbiFieldLayout)

    def initialize(
      @lib_name : String,
      @short_name : String,
      @full_name : String,
      @is_union : Bool,
      @is_packed : Bool,
      @byte_size : Int32,
      @alignment : Int32,
      @fields : Array(CAbiFieldLayout),
    )
      @field_map = Hash(String, CAbiFieldLayout).new
      @fields.each { |f| @field_map[f.name] = f }
    end
  end

  # Resolved C-ABI function import signature.
  struct CAbiFunImport
    property import_idx : Int32
    property lib_name : String
    property crystal_name : String
    property c_symbol : String
    property param_types : Array(String)
    property param_kinds : Array(CAbiPrimKind)
    property return_type : String
    property return_kind : CAbiPrimKind
    property variadic : Bool

    def initialize(
      @import_idx : Int32,
      @lib_name : String,
      @crystal_name : String,
      @c_symbol : String,
      @param_types : Array(String),
      @param_kinds : Array(CAbiPrimKind),
      @return_type : String,
      @return_kind : CAbiPrimKind,
      @variadic : Bool = false,
    )
    end
  end

  # Resolved C-ABI exported Crystal `fun` signature.
  struct CAbiFunExport
    property c_symbol : String
    property crystal_name : String
    property fn_idx : Int32
    property param_types : Array(String)
    property param_kinds : Array(CAbiPrimKind)
    property return_type : String
    property return_kind : CAbiPrimKind
    property param_sig_idxs : Array(Int32)
    property return_sig_idx : Int32

    def initialize(
      @c_symbol : String,
      @crystal_name : String,
      @fn_idx : Int32,
      @param_types : Array(String),
      @param_kinds : Array(CAbiPrimKind),
      @return_type : String,
      @return_kind : CAbiPrimKind,
      @param_sig_idxs : Array(Int32) = [] of Int32,
      @return_sig_idx : Int32 = -1,
    )
    end
  end

  # Resolved C-ABI callback / function-pointer signature (`Proc#pointer` / raw C fn call).
  struct CAbiCallbackSig
    property sig_idx : Int32
    property param_kinds : Array(CAbiPrimKind)
    property return_kind : CAbiPrimKind

    def initialize(@sig_idx : Int32, @param_kinds : Array(CAbiPrimKind), @return_kind : CAbiPrimKind)
    end

    def key : String
      "#{@return_kind.code}:#{@param_kinds.map(&.code).join(",")}"
    end
  end

  # Sub-operation selector constants passed in `seq_base[0]` for `NativeId::CAbiDispatch` (69).
  # Non-negative values (`0..32767`) invoke imported C function `#import_idx` directly!
  module CAbiDispatchOp
    PROC_TO_C_PTR       =  -1 # [op, proc_reg, sig_idx] -> 32-bit MIPS O32 trampoline address
    CALL_C_FN_PTR       =  -2 # [op, fn_ptr_reg, sig_idx, arg0, ...] -> result
    FIXED_MUL16         =  -3 # [op, a_q16, b_q16] -> (a * b) >> 16 via R5900 HI:LO
    FIXED_DIV16         =  -4 # [op, a_q16, b_q16] -> (a << 16) / b via 64/32 divider
    ENCODE_ADPCM_BLOCKS =  -5 # [op, pcm_ptr, num_blocks, stride, loop_flag, out_ptr, hist_ptr] -> blocks
    C_MEM_LOAD          =  -6 # [op, base_ptr, byte_offset, load_mode] -> value
    C_MEM_STORE         =  -7 # [op, base_ptr, byte_offset, val, store_mode] -> val
    EXTERN_VAR_ADDR     =  -8 # [op, ext_idx] -> 32-bit address of linked C global
    C_MEM_COPY          =  -9 # [op, dst_ptr, src_ptr, byte_count] -> dst_ptr via cshim_memcpy
    IMPORT_FN_ADDR      = -10 # [op, import_idx] -> 32-bit canonical MIPS O32 function address
    C_MEM_SET           = -11 # [op, dst_ptr, byte_val, byte_count] -> dst_ptr via cshim_memset
    C_MEM_CMP           = -12 # [op, ptr_a, ptr_b, byte_count] -> Int32 via cshim_memcmp
    C_STRLEN            = -13 # [op, cstr_ptr] -> Int32 byte length via cshim_strlen

    # `C_MEM_LOAD` modes (`byte_offset` + alignment/sign semantics)
    LOAD_U8          = 0
    LOAD_I8          = 1
    LOAD_U16_PACKED  = 2
    LOAD_I16_PACKED  = 3
    LOAD_U32_PACKED  = 4
    LOAD_U16_ALIGNED = 5
    LOAD_I16_ALIGNED = 6
    LOAD_U32_ALIGNED = 7
    LOAD_F64_PACKED  = 8
    LOAD_F64_ALIGNED = 9

    # `C_MEM_STORE` modes
    STORE_U8          = 0
    STORE_U16_PACKED  = 1
    STORE_U32_PACKED  = 2
    STORE_U16_ALIGNED = 3
    STORE_U32_ALIGNED = 4
    STORE_F64_PACKED  = 5
    STORE_F64_ALIGNED = 6
  end

  # Pure-Crystal, OpenSSL-free FIPS 180-4 SHA-256 (works identically on Windows, Unix, and `-Dwithout_openssl` WASM).
  module PureSha256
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

    @[AlwaysInline]
    private def self.rotr(x : UInt32, n : Int32) : UInt32
      (x >> n) | (x << (32 - n))
    end

    def self.hexdigest(data : Bytes) : String
      h0 = 0x6a09e667_u32
      h1 = 0xbb67ae85_u32
      h2 = 0x3c6ef372_u32
      h3 = 0xa54ff53a_u32
      h4 = 0x510e527f_u32
      h5 = 0x9b05688c_u32
      h6 = 0x1f83d9ab_u32
      h7 = 0x5be0cd19_u32

      bit_len = data.size.to_u64 &* 8_u64
      rem = (data.size + 9) % 64
      pad_zeros = rem == 0 ? 0 : (64 - rem)
      total_len = data.size + 1 + pad_zeros + 8
      buf = Bytes.new(total_len, 0_u8)
      buf.copy_from(data) if data.size > 0
      buf[data.size] = 0x80_u8
      8.times do |i|
        buf[total_len - 1 - i] = ((bit_len >> (i * 8)) & 0xFF_u64).to_u8
      end

      w = StaticArray(UInt32, 64).new(0_u32)
      offset = 0
      while offset < total_len
        16.times do |i|
          base = offset + (i * 4)
          w[i] = (buf[base].to_u32 << 24) | (buf[base + 1].to_u32 << 16) | (buf[base + 2].to_u32 << 8) | buf[base + 3].to_u32
        end
        (16...64).each do |i|
          s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
          s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
          w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        end

        a = h0; b = h1; c = h2; d = h3; e = h4; f = h5; g = h6; h = h7
        64.times do |i|
          s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
          ch = (e & f) ^ ((~e) & g)
          temp1 = h &+ s1 &+ ch &+ K[i] &+ w[i]
          s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
          maj = (a & b) ^ (a & c) ^ (b & c)
          temp2 = s0 &+ maj

          h = g; g = f; f = e
          e = d &+ temp1
          d = c; c = b; b = a
          a = temp1 &+ temp2
        end

        h0 &+= a; h1 &+= b; h2 &+= c; h3 &+= d
        h4 &+= e; h5 &+= f; h6 &+= g; h7 &+= h
        offset += 64
      end

      sprintf("%08x%08x%08x%08x%08x%08x%08x%08x", h0, h1, h2, h3, h4, h5, h6, h7)
    end
  end

  # Zero-CLI In-Process C17 / Freestanding C++17 -> MIPS R5900 Object Compiler Driver.
  # Operates 100% in-process with `ENV["PATH"] = ""` on desktop and inside WebAssembly.
  module CAbiCompiler
    CACHE_SCHEMA_TAG = "citrine-clang-24-mips-r5900-v2"

    {% unless flag?(:wasm32) %}
      alias NativeCompileFn = Proc(
        LibC::Char*, LibC::Char*, LibC::Char*, LibC::Char*,
        UInt8**, Int32*,
        LibC::Char*, Int32, Int32*, Int32*,
        LibC::Char*, Int32,
        Int32
      )
      alias NativeFreeFn = Proc(Void*, Nil)

      @@dll_loaded : Bool = false
      @@compile_fn : NativeCompileFn? = nil
      @@free_fn : NativeFreeFn? = nil

      private def self.ensure_native_cc_loaded! : Tuple(NativeCompileFn, NativeFreeFn)
        if @@dll_loaded
          if (cfn = @@compile_fn) && (ffn = @@free_fn)
            return {cfn, ffn}
          end
        end

        repo_root = File.expand_path("../../..", __DIR__)
        exe_dir = Process.executable_path.try { |p| File.dirname(p) } || ""

        {% if flag?(:win32) %}
          candidates = [] of String
          candidates << File.join(exe_dir, "citrine_cc.dll") unless exe_dir.empty?
          candidates << File.join(repo_root, "bin", "citrine_cc.dll")
          candidates << File.join(repo_root, "c_src", "lib", "windows-x86_64", "citrine_cc.dll")
          candidates.uniq!

          dll_path = candidates.find { |p| File.file?(p) }
          unless dll_path
            raise CompileError.new(
              "Embedded C/C++ MIPS compiler library 'citrine_cc.dll' not found (checked: #{candidates.join(", ")}). Run scripts/build_citrine_cc.ps1."
            )
          end

          utf16 = dll_path.gsub('/', '\\').to_utf16
          handle = LibCitrineWin32CC.LoadLibraryW(utf16.to_unsafe)
          if handle.null?
            raise CompileError.new("Failed loading embedded C/C++ compiler DLL at '#{dll_path}'")
          end

          comp_sym = LibCitrineWin32CC.GetProcAddress(handle, "citrine_cc_compile_mips_obj")
          free_sym = LibCitrineWin32CC.GetProcAddress(handle, "citrine_cc_free")
          if comp_sym.null? || free_sym.null?
            raise CompileError.new("Embedded C/C++ compiler DLL '#{dll_path}' is missing citrine_cc_compile_mips_obj / citrine_cc_free exports")
          end
        {% else %}
          ext = {% if flag?(:darwin) %} "dylib" {% else %} "so" {% end %}
          arch_dir = {% if flag?(:darwin) %} "macos" {% else %} "linux-x86_64" {% end %}
          candidates = [] of String
          candidates << File.join(exe_dir, "libcitrine_cc.#{ext}") unless exe_dir.empty?
          candidates << File.join(repo_root, "bin", "libcitrine_cc.#{ext}")
          candidates << File.join(repo_root, "c_src", "lib", arch_dir, "libcitrine_cc.#{ext}")
          candidates.uniq!

          so_path = candidates.find { |p| File.file?(p) }
          unless so_path
            raise CompileError.new("Embedded C/C++ MIPS compiler library 'libcitrine_cc.#{ext}' not found (checked: #{candidates.join(", ")}). Run scripts/build_citrine_cc.sh.")
          end
          handle = LibCitrinePosixDl.dlopen(so_path, 2) # RTLD_NOW
          if handle.null?
            err_ptr = LibCitrinePosixDl.dlerror
            dl_msg = err_ptr.null? ? "dlopen failed" : String.new(err_ptr)
            raise CompileError.new("Failed loading '#{so_path}': #{dl_msg}")
          end
          comp_sym = LibCitrinePosixDl.dlsym(handle, "citrine_cc_compile_mips_obj")
          free_sym = LibCitrinePosixDl.dlsym(handle, "citrine_cc_free")
          if comp_sym.null? || free_sym.null?
            raise CompileError.new("Library '#{so_path}' is missing citrine_cc_compile_mips_obj / citrine_cc_free")
          end
        {% end %}

        cfn = NativeCompileFn.new(comp_sym, Pointer(Void).null)
        ffn = NativeFreeFn.new(free_sym, Pointer(Void).null)
        @@compile_fn = cfn
        @@free_fn = ffn
        @@dll_loaded = true
        {cfn, ffn}
      end
    {% end %}

    def self.c_or_cpp_source?(path : String) : Bool
      ext = File.extname(path).downcase
      ext == ".c" || ext == ".cc" || ext == ".cpp" || ext == ".cxx" || ext == ".c++"
    end

    def self.object_or_archive?(path : String) : Bool
      ext = File.extname(path).downcase
      ext == ".o" || ext == ".obj" || ext == ".a"
    end

    def self.resolve_link_input_path(
      raw_path : String,
      origin_file : String,
      project_dir : String,
      line_number : Int32 = 1,
      column_number : Int32 = 1,
    ) : String
      clean = raw_path.strip
      if Path[clean].absolute? && File.file?(clean)
        return File.expand_path(clean)
      end

      bases = [] of String
      if !origin_file.empty? && !origin_file.starts_with?("/__citrine_sdk__")
        bases << File.dirname(File.expand_path(origin_file))
      end
      bases << File.expand_path(project_dir) unless project_dir.empty?
      bases << Dir.current
      bases.uniq!

      bases.each do |b|
        cand = File.expand_path(clean, b)
        return cand if File.file?(cand)
      end

      raise CompileError.new(
        "C-ABI @[Link] input file not found: '#{raw_path}' (searched in #{bases.join(", ")})",
        filename: origin_file.empty? ? nil : origin_file,
        line_number: line_number,
        column_number: column_number
      )
    end

    # Extracts `-I <dir>` / `-I<dir>` include directories from `cflags` for header cache fingerprinting.
    def self.extract_include_dirs(cflags : String, source_file : String, project_dir : String) : Array(String)
      dirs = [] of String
      dirs << File.dirname(source_file)
      dirs << project_dir unless project_dir.empty?

      tokens = split_flags(cflags)
      i = 0
      while i < tokens.size
        tok = tokens[i]
        if (tok == "-I" || tok == "-isystem") && (i + 1) < tokens.size
          inc = tokens[i + 1]
          dirs << (Path[inc].absolute? ? inc : File.expand_path(inc, project_dir))
          i += 2
          next
        elsif tok.size > 2 && tok.starts_with?("-I")
          inc = tok[2..]
          dirs << (Path[inc].absolute? ? inc : File.expand_path(inc, project_dir))
        end
        i += 1
      end
      dirs.uniq
    end

    def self.split_flags(flags : String) : Array(String)
      out = [] of String
      cur = IO::Memory.new
      in_s = false
      in_d = false
      i = 0
      bytes = flags.to_slice
      while i < bytes.size
        c = bytes[i].unsafe_chr
        if c == '\'' && !in_d
          in_s = !in_s
        elsif c == '"' && !in_s
          in_d = !in_d
        elsif !in_s && !in_d && c.ascii_whitespace?
          if cur.pos > 0
            out << cur.to_s
            cur.clear
          end
        else
          cur.write_byte(bytes[i])
        end
        i += 1
      end
      out << cur.to_s if cur.pos > 0
      out
    end

    # Computes deterministic SHA-256 over C/C++ translation unit + transitive local headers + cflags.
    def self.compute_tu_sha256(
      source_file : String,
      effective_cflags : String,
      project_dir : String,
    ) : String
      inc_dirs = extract_include_dirs(effective_cflags, source_file, project_dir)
      visited = Set(String).new
      ordered_files = [] of Tuple(String, String)
      queue = [source_file]

      while cur = queue.shift?
        norm_cur = File.expand_path(cur)
        next if visited.includes?(norm_cur)
        next unless File.file?(norm_cur)
        visited << norm_cur

        content = File.read(norm_cur)
        rel_key = norm_cur.gsub('\\', '/')
        ordered_files << {rel_key, content}

        cur_dir = File.dirname(norm_cur)
        content.each_line do |line|
          stripped = line.lstrip
          next unless stripped.starts_with?("#")
          if md = stripped.match(/\A#\s*include\s*([<"])([^>"]+)[>"]/)
            delim = md[1]
            hdr = md[2].strip
            search_roots = delim == "\"" ? ([cur_dir] + inc_dirs) : inc_dirs
            search_roots.each do |root|
              cand = File.expand_path(hdr, root)
              if File.file?(cand) && !visited.includes?(cand)
                queue << cand
                break
              end
            end
          end
        end
      end

      io = IO::Memory.new
      io << CACHE_SCHEMA_TAG << "\n"
      io << "ext:" << File.extname(source_file).downcase << "\n"
      io << "cflags:" << effective_cflags.strip << "\n"
      ordered_files.sort_by!(&.[0])
      ordered_files.each do |(path_k, body)|
        io << "---FILE:" << File.basename(path_k) << ":" << body.bytesize << "---\n"
        io << body << "\n"
      end
      PureSha256.hexdigest(io.to_slice)
    end

    # Normalizes relative `-I` / `-isystem` / `-include` paths in `cflags` against the `@[Link]` directive's
    # origin file directory first (e.g. inside an external `lib/<shard>/src/...` shard), falling back to `project_dir`.
    def self.normalize_directive_cflags(cflags : String, origin_file : String, project_dir : String) : String
      return "" if cflags.strip.empty?
      origin_dir = (!origin_file.empty? && !origin_file.starts_with?("/__citrine_sdk__")) ? File.dirname(File.expand_path(origin_file)) : ""
      resolve_rel = ->(raw_p : String, want_file : Bool) : String {
        return raw_p.gsub('\\', '/') if Path[raw_p].absolute?
        if !origin_dir.empty?
          cand = File.expand_path(raw_p, origin_dir)
          if want_file ? File.file?(cand) : Dir.exists?(cand)
            return cand.gsub('\\', '/')
          end
        end
        if !project_dir.empty?
          cand_proj = File.expand_path(raw_p, project_dir)
          if want_file ? File.file?(cand_proj) : Dir.exists?(cand_proj)
            return cand_proj.gsub('\\', '/')
          end
        end
        base = !origin_dir.empty? ? origin_dir : project_dir
        (base.empty? ? raw_p : File.expand_path(raw_p, base)).gsub('\\', '/')
      }

      tokens = split_flags(cflags)
      out = [] of String
      i = 0
      while i < tokens.size
        tok = tokens[i]
        if (tok == "-I" || tok == "-isystem" || tok == "-include") && (i + 1) < tokens.size
          resolved_inc = resolve_rel.call(tokens[i + 1], tok == "-include")
          out << tok
          out << (resolved_inc.includes?(' ') ? "\"#{resolved_inc}\"" : resolved_inc)
          i += 2
          next
        elsif tok.size > 2 && tok.starts_with?("-I")
          resolved_inc = resolve_rel.call(tok[2..], false)
          out << "-I"
          out << (resolved_inc.includes?(' ') ? "\"#{resolved_inc}\"" : resolved_inc)
          i += 1
          next
        end
        out << (tok.includes?(' ') ? "\"#{tok}\"" : tok)
        i += 1
      end
      out.join(" ")
    end

    # Resolves and compiles all `@[Link]` directives in `program` into cached `ELF32 EM_MIPS` `.o` / `.a` files.
    def self.compile_directives(
      directives : Array(CAbiLinkDirective),
      project_dir : String,
      release_mode : Bool = false,
    ) : Array(String)
      return [] of String if directives.empty?

      abs_proj = project_dir.empty? ? Dir.current : File.expand_path(project_dir)
      cache_dir = File.join(abs_proj, ".citrine", "cache", "c_abi")
      Dir.mkdir_p(cache_dir)

      linked_paths = [] of String
      seen_inputs = Set(String).new

      directives.each do |dir|
        eff_cflags = normalize_directive_cflags(dir.cflags.strip, dir.origin_file, abs_proj)
        if release_mode && !eff_cflags.includes?("-O")
          eff_cflags = eff_cflags.empty? ? "-O3" : "#{eff_cflags} -O3"
        end

        all_inputs = dir.sources.dup
        unless dir.ldflags.strip.empty?
          split_flags(dir.ldflags).each do |tok|
            next if tok.starts_with?("-")
            if object_or_archive?(tok) || c_or_cpp_source?(tok)
              all_inputs << tok
            end
          end
        end

        all_inputs.each do |raw_src|
          resolved = resolve_link_input_path(
            raw_src,
            dir.origin_file,
            abs_proj,
            dir.line_number,
            dir.column_number
          )

          if object_or_archive?(resolved)
            norm = resolved.gsub('\\', '/')
            if seen_inputs.add?(norm)
              linked_paths << norm
            end
          elsif c_or_cpp_source?(resolved)
            dedup_key = "#{resolved.gsub('\\', '/')}::#{eff_cflags}"
            next unless seen_inputs.add?(dedup_key)

            sha = compute_tu_sha256(resolved, eff_cflags, abs_proj)
            stem = File.basename(resolved, File.extname(resolved)).gsub(/[^A-Za-z0-9_\-]/, "_")
            cached_obj = File.join(cache_dir, "#{stem}_#{sha[0, 24]}.o")

            if !File.file?(cached_obj) || File.size(cached_obj) < 52
              obj_bytes = compile_single_tu_to_mips_obj(
                resolved,
                abs_proj,
                eff_cflags,
                sha,
                dir
              )
              File.write(cached_obj, obj_bytes)
            end

            linked_paths << cached_obj.gsub('\\', '/')
          else
            raise CompileError.new(
              "Unsupported @[Link] source extension '#{File.extname(resolved)}' for '#{raw_src}' (expected .c, .cpp, .cc, .cxx, .o, or .a)",
              filename: dir.origin_file.empty? ? nil : dir.origin_file,
              line_number: dir.line_number,
              column_number: dir.column_number
            )
          end
        end
      end

      linked_paths
    end

    private def self.compile_single_tu_to_mips_obj(
      source_file : String,
      working_dir : String,
      cflags : String,
      cache_sha : String,
      directive : CAbiLinkDirective,
    ) : Bytes
      {% if flag?(:wasm32) %}
        req_json = JSON.build do |j|
          j.object do
            j.field "source_path", source_file.gsub('\\', '/')
            j.field "working_dir", working_dir.gsub('\\', '/')
            j.field "cflags", cflags
            j.field "cache_sha", cache_sha
          end
        end

        obj_ptr = Pointer(UInt8).null
        obj_len = LibC::SizeT.new(0)
        err_file_ptr = Pointer(LibC::Char).null
        err_line = 0
        err_col = 0
        diag_ptr = Pointer(LibC::Char).null

        rc = LibCitrineWasmCCompiler.citrine_wasm_invoke_c_compiler(
          req_json,
          pointerof(obj_ptr),
          pointerof(obj_len),
          pointerof(err_file_ptr),
          pointerof(err_line),
          pointerof(err_col),
          pointerof(diag_ptr)
        )

        err_file = !err_file_ptr.null? ? String.new(err_file_ptr) : ""
        diag_msg = !diag_ptr.null? ? String.new(diag_ptr) : ""
        LibC.free(err_file_ptr.as(Void*)) unless err_file_ptr.null?
        LibC.free(diag_ptr.as(Void*)) unless diag_ptr.null?

        if rc != 0 || obj_ptr.null? || obj_len == 0
          LibC.free(obj_ptr.as(Void*)) unless obj_ptr.null?
          rep_file = err_file.empty? ? source_file : err_file
          rep_line = err_line > 0 ? err_line : directive.line_number
          rep_col = err_col > 0 ? err_col : directive.column_number
          clean_msg = diag_msg.strip.empty? ? "C/C++ compilation failed for '#{File.basename(source_file)}'" : diag_msg.strip
          raise CompileError.new(
            clean_msg,
            filename: rep_file,
            line_number: rep_line,
            column_number: rep_col
          )
        end

        bytes = Bytes.new(obj_len.to_i)
        bytes.copy_from(obj_ptr, obj_len.to_i)
        LibC.free(obj_ptr.as(Void*))
        bytes
      {% else %}
        compile_fn, free_fn = ensure_native_cc_loaded!
        source_code = File.read(source_file)

        obj_ptr = Pointer(UInt8).null
        obj_len = 0_i32
        err_file_buf = Bytes.new(1024, 0_u8)
        err_line = 0_i32
        err_col = 0_i32
        diag_buf = Bytes.new(16384, 0_u8)

        rc = compile_fn.call(
          source_file.to_unsafe,
          source_code.to_unsafe,
          working_dir.to_unsafe,
          cflags.to_unsafe,
          pointerof(obj_ptr),
          pointerof(obj_len),
          err_file_buf.to_unsafe.as(LibC::Char*),
          err_file_buf.size,
          pointerof(err_line),
          pointerof(err_col),
          diag_buf.to_unsafe.as(LibC::Char*),
          diag_buf.size
        )

        err_file_len = err_file_buf.index(0_u8) || err_file_buf.size
        diag_len = diag_buf.index(0_u8) || diag_buf.size
        err_file = err_file_len > 0 ? String.new(err_file_buf[0, err_file_len]) : ""
        diag_msg = diag_len > 0 ? String.new(diag_buf[0, diag_len]) : ""

        if rc != 0 || obj_ptr.null? || obj_len <= 0
          free_fn.call(obj_ptr.as(Void*)) unless obj_ptr.null?
          rep_file = err_file.empty? ? source_file : err_file
          rep_line = err_line > 0 ? err_line : directive.line_number
          rep_col = err_col > 0 ? err_col : directive.column_number
          clean_msg = diag_msg.strip.empty? ? "C/C++ compilation failed for '#{File.basename(source_file)}'" : diag_msg.strip
          raise CompileError.new(
            clean_msg,
            filename: rep_file,
            line_number: rep_line,
            column_number: rep_col
          )
        end

        bytes = Bytes.new(obj_len)
        bytes.copy_from(obj_ptr, obj_len)
        free_fn.call(obj_ptr.as(Void*))
        bytes
      {% end %}
    end
  end
end
