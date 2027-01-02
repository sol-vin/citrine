require "../compiler/opcode"
require "../compiler/cbc_container"
require "../compiler/c_abi_compiler"

module Citrine
  module ISO
    struct ProfileConstEntry
      getter type : UInt8
      getter u32_val : UInt32
      getter str_val : String
      getter f32_val : Float32

      def initialize(@type : UInt8, @u32_val : UInt32 = 0_u32, @str_val : String = "", @f32_val : Float32 = 0.0_f32)
      end
    end

    record ProfileCImport,
      idx : Int32,
      c_symbol : String,
      ret_kind : CAbiPrimKind,
      variadic : Bool,
      param_kinds : Array(CAbiPrimKind)

    record ProfileCExport,
      c_symbol : String,
      fn_idx : Int32,
      ret_kind : CAbiPrimKind,
      param_kinds : Array(CAbiPrimKind),
      ret_sig_idx : Int32 = -1,
      param_sig_idxs : Array(Int32) = [] of Int32

    record ProfileCCallbackSig,
      sig_idx : Int32,
      ret_kind : CAbiPrimKind,
      param_kinds : Array(CAbiPrimKind)

    record ProfileCExternVar,
      idx : Int32,
      c_symbol : String,
      kind : CAbiPrimKind

    # Lightweight static metadata manifest extracted directly from a `.cbc` binary
    # without executing or pre-simulating any user code on the host machine.
    class ProgramProfile
      property strings : Array(String)
      property constants : Array(ProfileConstEntry)
      property inline_asm_words : Array(UInt32)
      property has_button_checks : Bool
      property is_inline_assembly : Bool
      property has_audio : Bool
      property num_tracks : Int32
      property bank_dur_ms : UInt32
      property frames_per_bank : UInt32
      property boot_screen : Bool
      property has_peripherals : Bool
      property has_overlays : Bool
      property overlay_specs : Array(Tuple(UInt16, String, String)) # {id, target_name, source_path}
      property release_mode : Bool
      property c_objects : Array(String)
      property c_imports : Hash(Int32, ProfileCImport)
      property c_exports : Array(ProfileCExport)
      property c_callback_sigs : Hash(Int32, ProfileCCallbackSig)
      property c_extern_vars : Hash(Int32, ProfileCExternVar)

      def initialize(
        @strings = [] of String,
        @constants = [] of ProfileConstEntry,
        @inline_asm_words = [] of UInt32,
        @has_button_checks = false,
        @is_inline_assembly = false,
        @has_audio = false,
        @num_tracks = 1,
        @bank_dur_ms = 1195_u32,
        @frames_per_bank = 72_u32,
        @boot_screen = true,
        @has_peripherals = false,
        @has_overlays = false,
        @overlay_specs = [] of Tuple(UInt16, String, String),
        @release_mode = false,
        @c_objects = [] of String,
        @c_imports = Hash(Int32, ProfileCImport).new,
        @c_exports = [] of ProfileCExport,
        @c_callback_sigs = Hash(Int32, ProfileCCallbackSig).new,
        @c_extern_vars = Hash(Int32, ProfileCExternVar).new,
      )
      end

      private def self.parse_prim_token(tok : String) : Tuple(CAbiPrimKind, Int32)
        t = tok.strip
        if t.starts_with?("fp:")
          {CAbiPrimKind::ProcPtr, t[3..-1].to_i32? || -1}
        else
          {CAbiPrimKind.from_code(t), -1}
        end
      end

      private def self.parse_prim_csv(csv : String) : Array(CAbiPrimKind)
        return [] of CAbiPrimKind if csv.empty?
        csv.split(",").map { |c| CAbiPrimKind.from_code(c.strip) }
      end

      def self.from_cbc(bytes : Bytes?) : ProgramProfile
        profile = new
        decoded = CbcContainer.decode(bytes)
        return profile unless decoded

        decoded.strings.each do |s|
          profile.strings << s
          if s == "citrine:boot_screen:false"
            profile.boot_screen = false
          elsif s == "citrine:boot_screen:true"
            profile.boot_screen = true
          elsif s == "citrine:release\t1"
            profile.release_mode = true
          elsif s.starts_with?("citrine:c_obj\t")
            obj_p = s.split("\t", 2)[1]? || ""
            profile.c_objects << obj_p unless obj_p.empty?
          elsif s.starts_with?("citrine:c_import\t")
            parts = s.split("\t", 6)
            if parts.size >= 5
              if idx = parts[1].to_i32?
                c_sym = parts[2]
                ret_k = CAbiPrimKind.from_code(parts[3])
                var_f = parts[4] == "1"
                p_kinds = parse_prim_csv(parts[5]? || "")
                profile.c_imports[idx] = ProfileCImport.new(idx, c_sym, ret_k, var_f, p_kinds)
              end
            end
          elsif s.starts_with?("citrine:c_export\t")
            parts = s.split("\t", 5)
            if parts.size >= 4
              c_sym = parts[1]
              if fn_i = parts[2].to_i32?
                ret_k, ret_sig = parse_prim_token(parts[3])
                raw_csv = parts[4]? || ""
                p_kinds = [] of CAbiPrimKind
                p_sigs = [] of Int32
                unless raw_csv.empty?
                  raw_csv.split(",").each do |tok|
                    pk, psig = parse_prim_token(tok)
                    p_kinds << pk
                    p_sigs << psig
                  end
                end
                profile.c_exports << ProfileCExport.new(c_sym, fn_i, ret_k, p_kinds, ret_sig, p_sigs)
              end
            end
          elsif s.starts_with?("citrine:c_sig\t")
            parts = s.split("\t", 4)
            if parts.size >= 3
              if sig_i = parts[1].to_i32?
                ret_k = CAbiPrimKind.from_code(parts[2])
                p_kinds = parse_prim_csv(parts[3]? || "")
                profile.c_callback_sigs[sig_i] = ProfileCCallbackSig.new(sig_i, ret_k, p_kinds)
              end
            end
          elsif s.starts_with?("citrine:c_extvar\t")
            parts = s.split("\t", 4)
            if parts.size >= 4
              if idx = parts[1].to_i32?
                profile.c_extern_vars[idx] = ProfileCExternVar.new(idx, parts[2], CAbiPrimKind.from_code(parts[3]))
              end
            end
          elsif s.starts_with?("citrine:overlay:")
            # Format: "citrine:overlay:<id>:<target_name>:<source_path>"
            parts = s.split(":", 5)
            if parts.size == 5
              if oid = parts[2].to_u16?
                profile.has_overlays = true
                profile.overlay_specs << {oid, parts[3], parts[4]}
              end
            end
          end
        end

        decoded.constants.each do |ce|
          profile.constants << ProfileConstEntry.new(ce.raw_type, ce.u32_val, ce.str_val, ce.f32_val)
        end

        decoded.raw_instructions.each do |raw|
          instr = Instruction.new(raw)
          case instr.opcode
          when Opcode::InlineAsm
            profile.is_inline_assembly = true
            cidx = instr.imm16.to_i32
            if c = profile.constants[cidx]?
              profile.inline_asm_words << c.u32_val
            end
          when Opcode::CallNative
            native_id = instr.b > 0 ? instr.b.to_i32 : (instr.imm16.to_i32 & 0xFF)
            case native_id
            when 17, 18, 19
              profile.has_overlays = true
              profile.has_peripherals = true
            when 35, 36, 37, 220, 221, 222, 223, 224, 225, 226
              profile.has_audio = true
            when 40, 41, 42, 43, 44, 45, 46, 47, 48
              profile.has_button_checks = true
            when 72..79, 112..119, 212..219, 243, 247..255
              profile.has_peripherals = true
            end
          end
        end

        profile
      end
    end
  end
end
