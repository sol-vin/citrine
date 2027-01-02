require "../spec_helper"
require "file_utils"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/compiler/c_abi_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/debugger/radare2_bridge"

describe "Citrine Embedded Clang 24 MIPS R5900 Compiler (Zero External CLI Subprocesses)" do
  it "compiles C17 and freestanding C++17 (via extern \"C\" header) 100% in-process with PATH='', caches SHA-256 .o files, and links clean PS2 BOOT.ELF" do
    orig_path = ENV["PATH"]?
    tmp_dir = File.join(Dir.tempdir, "citrine_c_abi_zero_cli_#{Random::Secure.hex(4)}")
    c_src_dir = File.join(tmp_dir, "c_src")
    Dir.mkdir_p(c_src_dir)

    begin
      # Wipe PATH completely so any hidden `Process.run("clang" / "ee-gcc" / "ee-ld")` fails immediately!
      ENV["PATH"] = ""

      File.write(File.join(c_src_dir, "dsp_unit.h"), <<-C)
        #ifndef DSP_UNIT_H
        #define DSP_UNIT_H
        #include <stdint.h>
        #include <stddef.h>

        #define DSP_MAGIC_BIAS 100

        int32_t dsp_compute_mix(int32_t a, int32_t b, float gain);
        int32_t dsp_format_status(char *dst, size_t cap, const char *label, int32_t code);
        #endif
      C

      File.write(File.join(c_src_dir, "dsp_unit.c"), <<-C)
        #include "dsp_unit.h"
        #include <math.h>
        #include <stdio.h>
        #include <string.h>

        int32_t dsp_compute_mix(int32_t a, int32_t b, float gain) {
          float mag = sqrtf((float)(a * a + b * b)) * gain;
          return (int32_t)roundf(mag) + DSP_MAGIC_BIAS;
        }

        int32_t dsp_format_status(char *dst, size_t cap, const char *label, int32_t code) {
          return snprintf(dst, cap, "%s:%d", label, (int)code);
        }
      C

      File.write(File.join(c_src_dir, "synth_core.hpp"), <<-CPP)
        #ifndef SYNTH_CORE_HPP
        #define SYNTH_CORE_HPP
        #include <stdint.h>

        class SynthCore {
        public:
          explicit SynthCore(float freq) : freq_(freq), phase_(0.0) {}
          virtual ~SynthCore() = default;

          virtual float step(float dt) {
            phase_ += (double)freq_ * (double)dt;
            return (float)phase_;
          }

        private:
          float freq_;
          double phase_;
        };
        #endif
      CPP

      File.write(File.join(c_src_dir, "synth_c_api.h"), <<-C)
        #ifndef SYNTH_C_API_H
        #define SYNTH_C_API_H
        #include <stdint.h>

        #ifdef __cplusplus
        extern "C" {
        #endif

        int32_t synth_boot_tag(void);
        void *synth_new(float freq);
        float synth_step(void *handle, float dt);
        void synth_free(void *handle);

        #ifdef __cplusplus
        }
        #endif
        #endif
      C

      File.write(File.join(c_src_dir, "synth_core.cpp"), <<-CPP)
        #include "synth_core.hpp"
        #include "synth_c_api.h"

        namespace {
        struct BootCanary {
          int32_t value;
          BootCanary() : value(0x5150C77) {}
        };
        BootCanary g_boot_canary;
        }

        extern "C" int32_t synth_boot_tag(void) {
          return g_boot_canary.value;
        }

        extern "C" void *synth_new(float freq) {
          return new SynthCore(freq);
        }

        extern "C" float synth_step(void *handle, float dt) {
          if (!handle) return 0.0f;
          return static_cast<SynthCore *>(handle)->step(dt);
        }

        extern "C" void synth_free(void *handle) {
          delete static_cast<SynthCore *>(handle);
        }
      CPP

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        @[Link(sources: ["c_src/dsp_unit.c", "c_src/synth_core.cpp"], cflags: "-O2 -I c_src")]
        lib LibZeroCliTest
          fun compute_mix = dsp_compute_mix(a : Int32, b : Int32, gain : Float32) : Int32
          fun format_status = dsp_format_status(dst : LibC::Char*, cap : UInt32, label : LibC::Char*, code : Int32) : Int32
          fun boot_tag = synth_boot_tag : Int32
          fun synth_new(freq : Float32) : Void*
          fun synth_step(handle : Void*, dt : Float32) : Float32
          fun synth_free(handle : Void*) : Void
        end

        mix = LibZeroCliTest.compute_mix(3, 4, 2.0_f32)
        buf = Pointer(UInt8).malloc(32)
        LibZeroCliTest.format_status(buf.as(LibC::Char*), 32_u32, "OK", mix)
        s = LibZeroCliTest.synth_new(440.0_f32)
        ph = LibZeroCliTest.synth_step(s, 0.01_f32)
        LibZeroCliTest.synth_free(s)
        puts "\#{String.new(buf.as(LibC::Char*))} tag=\#{LibZeroCliTest.boot_tag} ph=\#{ph.to_i}"
        GC.free(buf.as(Void*))
      CR

      src_text = File.read(main_cr)
      prog = Citrine::DslParser.new(main_cr).parse(src_text)
      cbc = Citrine::BytecodeCompiler.new(main_cr).compile(prog)

      cache_dir = File.join(tmp_dir, ".citrine", "cache", "c_abi")
      Dir.exists?(cache_dir).should be_true
      obj_files = Dir.children(cache_dir).select(&.ends_with?(".o")).sort
      obj_files.size.should eq(2)

      # Verify each generated .o is a genuine 32-bit little-endian MIPS R5900 relocatable ELF (ET_REL=1, EM_MIPS=8)
      obj_mtimes = Hash(String, Time).new
      obj_files.each do |fname|
        full_o = File.join(cache_dir, fname)
        raw = File.read(full_o).to_slice
        raw.size.should be > 64
        raw[0, 4].should eq(Bytes[0x7F, 0x45, 0x4C, 0x46])
        raw[4].should eq(1_u8) # ELFCLASS32
        raw[5].should eq(1_u8) # ELFDATA2LSB
        e_type = raw[16].to_u16 | (raw[17].to_u16 << 8)
        e_machine = raw[18].to_u16 | (raw[19].to_u16 << 8)
        e_type.should eq(1_u16)    # ET_REL
        e_machine.should eq(8_u16) # EM_MIPS
        obj_mtimes[fname] = File.info(full_o).modification_time
      end

      # Build full PS2 BOOT.ELF and audit memory map + symbols with PATH=""
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty

      # Second compile with identical sources + headers hits deterministic SHA-256 cache without rewriting .o files
      sleep 20.milliseconds
      prog2 = Citrine::DslParser.new(main_cr).parse(src_text)
      _cbc2 = Citrine::BytecodeCompiler.new(main_cr).compile(prog2)
      obj_files.each do |fname|
        full_o = File.join(cache_dir, fname)
        File.info(full_o).modification_time.should eq(obj_mtimes[fname])
      end

      # Mutating transitive `#include "dsp_unit.h"` invalidates the SHA-256 fingerprint and compiles a new .o
      File.write(File.join(c_src_dir, "dsp_unit.h"), File.read(File.join(c_src_dir, "dsp_unit.h")).sub("100", "250"))
      prog3 = Citrine::DslParser.new(main_cr).parse(src_text)
      _cbc3 = Citrine::BytecodeCompiler.new(main_cr).compile(prog3)
      after_objs = Dir.children(cache_dir).select(&.ends_with?(".o"))
      after_objs.size.should eq(3)
    ensure
      ENV["PATH"] = orig_path || ""
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "maps Clang C17 and C++17 header/source errors to Citrine::CompileError with exact file, line, and column when PATH=''" do
    orig_path = ENV["PATH"]?
    tmp_dir = File.join(Dir.tempdir, "citrine_c_abi_diag_#{Random::Secure.hex(4)}")
    Dir.mkdir_p(File.join(tmp_dir, "c_src"))

    begin
      ENV["PATH"] = ""

      # 1. Direct .c error at line 5
      broken_c = File.join(tmp_dir, "c_src", "broken.c")
      File.write(broken_c, <<-C)
        #include <stdint.h>

        int32_t bad_func(int32_t x) {
          int32_t y = x + 1;
          return undeclared_identifier_xyz + y;
        }
      C

      main_c_err = File.join(tmp_dir, "main_c_err.cr")
      File.write(main_c_err, <<-CR)
        @[Link(sources: ["c_src/broken.c"])]
        lib LibBrokenC
          fun bad_func(x : Int32) : Int32
        end
        puts LibBrokenC.bad_func(1)
      CR

      prog_c = Citrine::DslParser.new(main_c_err).parse(File.read(main_c_err))
      err_c = expect_raises(Citrine::CompileError) do
        Citrine::BytecodeCompiler.new(main_c_err).compile(prog_c)
      end
      err_c.filename.not_nil!.gsub('\\', '/').should end_with("c_src/broken.c")
      err_c.line_number.should eq(5)
      err_c.column_number.not_nil!.should be > 0
      err_c.message.not_nil!.should contain("undeclared_identifier_xyz")

      # 2. Error inside an included C++ header (`bad_header.hpp` line 4) included by `bridge.cpp`
      bad_hdr = File.join(tmp_dir, "c_src", "bad_header.hpp")
      File.write(bad_hdr, <<-CPP)
        #pragma once
        struct BrokenWidget {
          int ok_field;
          UnknownCppType missing_type_member;
        };
      CPP

      bridge_cpp = File.join(tmp_dir, "c_src", "bridge.cpp")
      File.write(bridge_cpp, <<-CPP)
        #include "bad_header.hpp"
        extern "C" int widget_ping(void) { return 1; }
      CPP

      main_cpp_err = File.join(tmp_dir, "main_cpp_err.cr")
      File.write(main_cpp_err, <<-CR)
        @[Link(sources: ["c_src/bridge.cpp"], cflags: "-I c_src")]
        lib LibBrokenCpp
          fun widget_ping : Int32
        end
        puts LibBrokenCpp.widget_ping
      CR

      prog_cpp = Citrine::DslParser.new(main_cpp_err).parse(File.read(main_cpp_err))
      err_cpp = expect_raises(Citrine::CompileError) do
        Citrine::BytecodeCompiler.new(main_cpp_err).compile(prog_cpp)
      end
      err_cpp.filename.not_nil!.gsub('\\', '/').should end_with("c_src/bad_header.hpp")
      err_cpp.line_number.should eq(4)
      err_cpp.column_number.not_nil!.should be > 0
      err_cpp.message.not_nil!.should contain("UnknownCppType")
    ensure
      ENV["PATH"] = orig_path || ""
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "compiles 2D inline C arrays, aliased enum bounds, two-way lib fun pointers (>24), pointer memory ops, C-string strlen, and PSMT8 textures into valid MIPS R5900 ELF" do
    tmp_dir = File.join(Dir.tempdir, "citrine_c_abi_stress_#{Random::Secure.hex(4)}")
    c_src_dir = File.join(tmp_dir, "c_src")
    Dir.mkdir_p(c_src_dir)

    begin
      File.write(File.join(c_src_dir, "layout_verify.c"), <<-C)
        #include <stdint.h>
        #include <stddef.h>

        typedef struct {
          int16_t bbox[4][2];
          int32_t powers[6];
          uint8_t label[16 + 1];
          int32_t tag;
        } StressNode;

        int32_t c_stress_sizeof(void) {
          return (int32_t)sizeof(StressNode);
        }

        int32_t c_stress_tag_offset(void) {
          return (int32_t)offsetof(StressNode, tag);
        }

        int32_t c_read_bbox_sum(const StressNode* n) {
          int32_t sum = 0;
          for (int i = 0; i < 4; ++i) {
            for (int j = 0; j < 2; ++j) {
              sum += (int32_t)n->bbox[i][j];
            }
          }
          return sum;
        }
      C

      # Generate 24 distinct top-level fun exports and lib fun imports to verify
      # IMPORT_FN_ADDR handles >16 C function pointers with 0 callback trampoline slots
      fun_decls = String.build do |io|
        24.times do |i|
          io << "  fun act_fn_#{i}(ctx : Void*) : Void\n"
        end
      end
      fun_exports = String.build do |io|
        24.times do |i|
          io << "fun act_fn_#{i}(ctx : Void*) : Void\n  p = ctx.as(Pointer(Int32))\n  p.value = p.value + #{i + 1}\nend\n"
        end
      end
      fn_ptr_checks = String.build do |io|
        24.times do |i|
          io << "  fp_#{i} = (->LibStress.act_fn_#{i}).pointer\n"
          io << "  LibStress::ActionP1.new(fp_#{i}, Pointer(Void).null).call(acc.as(Void*))\n"
        end
      end

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        require "citrine"

        MAX_LABEL = 16
        MAX_LABEL_BUF = MAX_LABEL + 1
        BASE_RATE = 35

        module OuterScope
          enum PowerKind
            Strength = 0
            Invis    = 1
            RadSuit  = 2
            AllMap   = 3
            Infrared = 4
            Flight   = 5
            NUMPOWERS = 6
          end

          enum ComputedFlags
            MASK = (8 + 16 + 32)
            TICS = 30 * BASE_RATE
          end
        end

        @[Link(sources: ["c_src/layout_verify.c"], cflags: "-O2")]
        lib LibStress
          alias PowerAlias = OuterScope::PowerKind
          alias ActionP1 = Void* -> Void

          struct StressNode
            bbox : Int16[4][2]
            powers : Int32[PowerAlias::NUMPOWERS]
            label : UInt8[MAX_LABEL_BUF]
            tag : Int32
          end

          fun c_stress_sizeof : Int32
          fun c_stress_tag_offset : Int32
          fun c_read_bbox_sum(n : StressNode*) : Int32
        #{fun_decls}
        end

        #{fun_exports}

        module Holder
          @@shared_node = LibStress::StressNode.new

          def self.run_test : Int32
            p_shared = pointerof(@@shared_node)
            p_shared.value.tag = OuterScope::ComputedFlags::MASK.value + OuterScope::ComputedFlags::TICS.value
            p_shared.value.bbox[0][0] = 10_i16
            p_shared.value.bbox[0][1] = 20_i16
            ((p_shared.value.bbox.to_unsafe + 1).value.to_unsafe + 1).value = 40_i16
            p_shared.value.bbox[3][1] = 70_i16

            sz_bbox = sizeof(typeof(@@shared_node.bbox))
            sz_powers = sizeof(typeof(@@shared_node.powers))

            same_fn = (->LibStress.act_fn_0).pointer == (->LibStress.act_fn_0).pointer ? 1 : 0

            acc = Pointer(Int32).malloc(1)
            acc.value = 0
        #{fn_ptr_checks}

            # Pointer memory primitives + C-string roundtrip
            b1 = Pointer(UInt8).malloc(16)
            b2 = Pointer(UInt8).malloc(16)
            b1.fill(0x41_u8, 8)
            b1[8] = 0_u8
            b2.clear(16)
            b2.copy_from(b1, 9)
            cmp = b1.memcmp(b2, 9)
            s = String.new(b2)
            raw_p = s.to_unsafe
            sl = s.to_slice

            # PSMT8 texture API check
            pix = Pointer(UInt8).malloc(64 * 64)
            clut = Pointer(UInt32).malloc(256)
            tex = Texture.create_psmt8(64, 64, pix, clut)
            tex.update_raw(pix, clut)

            LibStress.c_stress_sizeof + LibStress.c_stress_tag_offset + LibStress.c_read_bbox_sum(p_shared) +
              sz_bbox + sz_powers + same_fn + acc.value + cmp + s.bytesize + sl.size + raw_p[0].to_i32
          end
        end

        puts Holder.run_test
      CR

      src_text = File.read(main_cr)
      prog = Citrine::DslParser.new(main_cr).parse(src_text)
      compiler = Citrine::BytecodeCompiler.new(main_cr)
      cbc = compiler.compile(prog)

      layout = compiler.c_records["LibStress::StressNode"]
      # bbox: 4*2*2 = 16 (off 0), powers: 6*4 = 24 (off 16), label: 17 (off 40), pad 3 -> tag: 4 (off 60) => total 64
      layout.byte_size.should eq(64)
      layout.field_map["tag"].byte_offset.should eq(60)
      layout.field_map["bbox"].byte_size.should eq(16)
      layout.field_map["powers"].byte_size.should eq(24)

      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty
    ensure
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "handles module-scoped ProcPointers, Int16/Int8 bounds, dead lib symbol pruning, not_nil! monomorphism, and shared DivMod/fcall/C-ABI trampolines" do
    tmp_dir = File.join(Dir.tempdir, "citrine_dooci_regressions_#{Random::Secure.hex(4)}")
    Dir.mkdir_p(File.join(tmp_dir, "c_src"))

    begin
      File.write(File.join(tmp_dir, "c_src", "live_only.c"), <<-C)
        #include <stdint.h>
        int32_t live_c_entry(int32_t x);
        int32_t call_back_into_crystal(int32_t v) {
          return live_c_entry(v) + 7;
        }
      C

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        require "citrine"

        @[Link(sources: ["c_src/live_only.c"], cflags: "-O2")]
        lib LibPruneCheck
          FONT_START = 33
          FONT_END   = 95
          FONT_SIZE  = (FONT_END - FONT_START + 1)
          BIG_FONT   = (FONT_SIZE * 1000)
          MSG_HDR    = (('a'.ord << 8) + 'm'.ord)
          FLOOR_Z    = LibC::Int::MIN
          alias ByteT = LibC::UChar
          alias LightByte = ByteT

          struct PostRec
            topdelta : ByteT
            length : ByteT
            ammo : AmmoAlias
          end

          struct SlotWrap
            posts : PostRec[2]
          end

          alias ColumnRec = PostRec
          alias IterCb = Int32 -> Int32
          alias AmmoAlias = ScopedEngine::AmmoKind

          fun call_back_into_crystal(v : Int32) : Int32
          fun iter_via_c_abi = IterViaCAbi(v : Int32, cb : IterCb) : Int32
          # Unimplemented C prototype intentionally never called: must be pruned from ELF imports!
          fun never_implemented_c_symbol(a : Int32, b : Void*) : Int32
        end

        fun live_c_entry(x : Int32) : Int32
          (x // -3) + (x % -3)
        end

        fun iter_via_c_abi = IterViaCAbi(v : Int32, cb : LibPruneCheck::IterCb) : Int32
          cb.call(v)
        end

        fun dead_unreferenced_export(x : Int32) : Int32
          x * 99
        end

        module ScopedEngine
          enum AmmoKind
            Clip
            Shell
            NUMAMMO
          end

          SAVE_DIR_CONST = "BISCPS-99999TEST"
          class_property zone_mb : Int32 = 6

          class Pt
            property x : Int32
            property y : Int32
            def initialize(@x : Int32 = 0, @y : Int32 = 0); end
          end

          class Seg
            property a : Pt?
            def initialize(@a : Pt? = nil); end
          end

          def self.on_select(choice : Int32) : Int32
            choice + Int16::MAX.to_i32 + Int16::MIN.to_i32 + Int8::MAX.to_i32 + Int8::MIN.to_i32
          end

          def self.run : Int32
            ScopedEngine.zone_mb += 2
            dir = SAVE_DIR_CONST
            cb = ->on_select(Int32)
            seg = Seg.new(Pt.new(12, 34))
            pt = seg.a.not_nil!
            col_buf = Pointer(UInt8).malloc(4)
            col_buf[0] = 3_u8
            col_buf[1] = 9_u8
            col_p = col_buf.as(LibPruneCheck::ColumnRec*)
            lt_p = col_buf.as(LibPruneCheck::LightByte*)
            col_sum = col_p.value.topdelta.to_i32 + col_p.value.length.to_i32 + (lt_p + 1).value.to_i32
            tmp_g = GC.malloc(32)
            GC.free(tmp_g)
            ptr_table = Pointer(Pointer(UInt8)).malloc(2)
            ptr_table[0] = col_buf
            const_chk = LibPruneCheck::BIG_FONT + LibPruneCheck::MSG_HDR + (LibPruneCheck::FLOOR_Z < 0 ? 1 : 0) + LibPruneCheck::AmmoAlias::NUMAMMO.value + LibPruneCheck::AmmoAlias.new(1).value
            u_span = 0x20000000_u32
            u_ang180 = 0x80000000_u32
            inv_scale = (0xffffffff_u32 // 65536_u32).to_i32!
            u_chk = (u_span >= u_ang180 ? 100 : 1) + ((0xA0000000_u32 >> 28).to_i32) + (-17).tdiv(5) + (-17).remainder(5) + (-1).to_u8!.to_i32 + (inv_scale == 65535 ? 1 : 0)
            wraps = Pointer(LibPruneCheck::SlotWrap).malloc(2)
            ((wraps + 0).value.posts.to_unsafe + 1).value.ammo = LibPruneCheck::AmmoAlias::Shell
            enum_fld_v = ((wraps + 0).value.posts.to_unsafe + 1).value.ammo.value
            pdiff_plus_one = ((col_p + 1) - col_p) + 1 + enum_fld_v
            iter_res = LibPruneCheck.iter_via_c_abi(7, ->LibPruneCheck.call_back_into_crystal)
            cb.call(pt.x + pt.y) + LibPruneCheck.call_back_into_crystal(-10) + iter_res + ScopedEngine.zone_mb + dir.bytesize + col_sum + ptr_table[0][0].to_i32 + const_chk + u_chk + pdiff_plus_one
          end
        end

        puts ScopedEngine.run
      CR

      src_text = File.read(main_cr)
      prog = Citrine::DslParser.new(main_cr).parse(src_text)
      cbc = Citrine::BytecodeCompiler.new(main_cr).compile(prog)

      decoded = Citrine::CbcContainer.decode(cbc).not_nil!
      run_fn = decoded.functions.find { |f| f.name == "ScopedEngine.run" }.not_nil!
      # `seg.a.not_nil!.x` must resolve monomorphically without emitting `CallNative::TypeIsA`
      has_type_isa = decoded.raw_instructions[run_fn.offset, run_fn.count].any? do |raw|
        ins = Citrine::Instruction.new(raw)
        ins.opcode == Citrine::Opcode::CallNative &&
          (ins.b > 0 ? ins.b.to_u16 : (ins.imm16 & 0xFF_u16)) == Citrine::NativeId::TypeIsA.value
      end
      has_type_isa.should be_false
      # Pointer(Pointer(UInt8)).malloc must allocate scannable heap memory (UserPointerMallocBytes) so GC traces nested pointers
      has_scannable_ptr_table = decoded.raw_instructions[run_fn.offset, run_fn.count].any? do |raw|
        ins = Citrine::Instruction.new(raw)
        ins.opcode == Citrine::Opcode::CallNative &&
          (ins.b > 0 ? ins.b.to_u16 : (ins.imm16 & 0xFF_u16)) == Citrine::NativeId::UserPointerMallocBytes.value
      end
      has_scannable_ptr_table.should be_true
      has_div_u32 = decoded.raw_instructions[run_fn.offset, run_fn.count].any? do |raw|
        ins = Citrine::Instruction.new(raw)
        ins.opcode == Citrine::Opcode::DivMod && ins.subop == Citrine::DivModSubOp::DivU32.value
      end
      has_div_u32.should be_true
      decoded.constants.any? { |cm| cm.type == Citrine::ConstType::String && cm.str_val == "BISCPS-99999TEST" }.should be_true
      decoded.constants.any? { |cm| cm.type == Citrine::ConstType::Int32 && cm.int_val == 63000 }.should be_true
      decoded.strings.any? { |s| s.starts_with?("citrine:c_export\tIterViaCAbi\t") && s.includes?("i32,fp:") }.should be_true

      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)
      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty
    ensure
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end
end
