require "../spec_helper"
require "file_utils"
require "../../src/citrine/parser/dsl_parser"
require "../../src/citrine/compiler/bytecode_compiler"
require "../../src/citrine/compiler/c_abi_compiler"
require "../../src/citrine/iso/elf_builder"
require "../../src/citrine/debugger/radare2_bridge"
require "../../src/citrine/cradare2/r5900_disassembler"

# Builds a standard GNU `ar` static archive (`!<arch>\n`) in pure Crystal for zero-CLI `.a` linker testing.
private def build_gnu_ar_archive(members : Array(Tuple(String, Bytes))) : Bytes
  io = IO::Memory.new
  io.write("!<arch>\n".to_slice)
  members.each do |(name, payload)|
    hdr_name = "#{name}/".ljust(16, ' ')[0, 16]
    mtime_str = "0".ljust(12, ' ')
    uid_str = "0".ljust(6, ' ')
    gid_str = "0".ljust(6, ' ')
    mode_str = "100644".ljust(8, ' ')
    size_str = payload.size.to_s.ljust(10, ' ')
    io.write(hdr_name.to_slice)
    io.write(mtime_str.to_slice)
    io.write(uid_str.to_slice)
    io.write(gid_str.to_slice)
    io.write(mode_str.to_slice)
    io.write(size_str.to_slice)
    io.write("`\n".to_slice)
    io.write(payload)
    io.write_byte('\n'.ord.to_u8) if payload.size.odd?
  end
  io.to_slice
end

describe "Citrine Pure-Crystal MIPS ELF32 Static Linker (CAbiLinker) & --release Pointer Ops" do
  it "pulls GNU ar (.a) archive members on demand and strips dead C functions (--gc-sections)" do
    orig_path = ENV["PATH"]?
    tmp_dir = File.join(Dir.tempdir, "citrine_c_abi_ar_spec_#{Random::Secure.hex(4)}")
    Dir.mkdir_p(tmp_dir)

    begin
      ENV["PATH"] = ""

      used_c = File.join(tmp_dir, "used_member.c")
      File.write(used_c, <<-C)
        #include <stdint.h>

        int32_t ar_live_entry(int32_t x) {
          return (x * 7) + 3;
        }

        int32_t ar_dead_function_in_live_tu(int32_t x) {
          return x * 9999;
        }
      C

      unused_c = File.join(tmp_dir, "unused_member.c")
      File.write(unused_c, <<-C)
        #include <stdint.h>
        extern int32_t nonexistent_unresolved_external(void);

        int32_t ar_unreferenced_member_fn(void) {
          return nonexistent_unresolved_external();
        }
      C

      # Compile both .c files into MIPS .o buffers via embedded Clang 24
      dirs = [
        Citrine::CAbiLinkDirective.new("LibTmp", sources: ["used_member.c", "unused_member.c"], cflags: "-O2", origin_file: File.join(tmp_dir, "seed.cr")),
      ]
      objs = Citrine::CAbiCompiler.compile_directives(dirs, tmp_dir)
      objs.size.should eq(2)

      ar_bytes = build_gnu_ar_archive([
        {"used_member.o", File.read(objs[0]).to_slice},
        {"unused_member.o", File.read(objs[1]).to_slice},
      ])
      ar_path = File.join(tmp_dir, "libcustom_dsp.a")
      File.write(ar_path, ar_bytes)

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        @[Link(ldflags: "libcustom_dsp.a")]
        lib LibCustomArchive
          fun live_entry = ar_live_entry(x : Int32) : Int32
        end

        puts LibCustomArchive.live_entry(5)
      CR

      prog = Citrine::DslParser.new(main_cr).parse(File.read(main_cr))
      cbc = Citrine::BytecodeCompiler.new(main_cr).compile(prog)
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)

      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.errors.should be_empty
      audit.valid.should be_true

      dis = Citrine::Cradare2::R5900Disassembler.new(elf_bytes)
      sym_names = dis.symbols.map(&.name)
      sym_names.should contain("ar_live_entry")
      sym_names.should_not contain("ar_dead_function_in_live_tu")
      sym_names.should_not contain("ar_unreferenced_member_fn")
    ensure
      ENV["PATH"] = orig_path || ""
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "deduplicates C++17 STB_WEAK inline/template symbols across TUs, places .init_array & .c_bss, and rejects duplicate strong symbols" do
    orig_path = ENV["PATH"]?
    tmp_dir = File.join(Dir.tempdir, "citrine_c_abi_cpp_link_#{Random::Secure.hex(4)}")
    Dir.mkdir_p(tmp_dir)

    begin
      ENV["PATH"] = ""

      File.write(File.join(tmp_dir, "shared_tmpl.hpp"), <<-CPP)
        #pragma once
        #include <stdint.h>

        template <typename T>
        __attribute__((noinline)) T weak_clamp_tmpl(T v, T lo, T hi) {
          return v < lo ? lo : (v > hi ? hi : v);
        }

        inline __attribute__((noinline)) int32_t weak_inline_bonus(int32_t x) {
          return x + 42;
        }
      CPP

      File.write(File.join(tmp_dir, "tu_a.cpp"), <<-CPP)
        #include "shared_tmpl.hpp"

        int32_t g_large_c_bss[2048];
        static volatile int32_t s_ctor_sum = 0;

        __attribute__((constructor)) static void init_tu_a(void) {
          s_ctor_sum = s_ctor_sum + 11;
        }

        extern "C" int32_t cpp_tu_a_eval(int32_t v) {
          g_large_c_bss[v & 2047] = 77;
          return weak_clamp_tmpl<int32_t>(v, 0, 100) + weak_inline_bonus(s_ctor_sum) + g_large_c_bss[v & 2047];
        }
      CPP

      File.write(File.join(tmp_dir, "tu_b.cpp"), <<-CPP)
        #include "shared_tmpl.hpp"

        static int32_t s_ctor_b = 0;
        __attribute__((constructor)) static void init_tu_b(void) {
          s_ctor_b = 22;
        }

        extern "C" int32_t cpp_tu_b_eval(int32_t v) {
          return weak_clamp_tmpl<int32_t>(v, -50, 50) + weak_inline_bonus(s_ctor_b);
        }
      CPP

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        @[Link(sources: ["tu_a.cpp", "tu_b.cpp"], cflags: "-O1 -I .")]
        lib LibWeakCpp
          fun eval_a = cpp_tu_a_eval(v : Int32) : Int32
          fun eval_b = cpp_tu_b_eval(v : Int32) : Int32
        end

        puts LibWeakCpp.eval_a(120) + LibWeakCpp.eval_b(10)
      CR

      prog = Citrine::DslParser.new(main_cr).parse(File.read(main_cr))
      cbc = Citrine::BytecodeCompiler.new(main_cr).compile(prog)
      elf_bytes = Citrine::ElfBuilder.build_default_runner_elf(cbc, boot_screen: false)

      audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)
      audit.errors.should be_empty
      audit.valid.should be_true
      audit.unbound_symbols.should be_empty

      c_bss_sec = audit.sections.find { |sc| sc.name == ".c_bss" }
      c_bss_sec.should_not be_nil
      c_bss_sec.not_nil!.vsize.should be >= 8192_u32
      c_bss_sec.not_nil!.kind.should eq("NOBITS")
      (c_bss_sec.not_nil!.vaddr + c_bss_sec.not_nil!.vsize).should be <= Citrine::Runtime::MemoryMap::RODATA_LIMIT

      data_seg = audit.segments.find { |sg| sg.vaddr > Citrine::Runtime::MemoryMap::RODATA_BASE }
      data_seg.should_not be_nil
      data_seg.not_nil!.vsize.should be >= (data_seg.not_nil!.filesz + 8192_u32)

      # Verify duplicate STRONG symbol definitions across two .c files raise a clear CompileError
      File.write(File.join(tmp_dir, "dup1.c"), "int clash_fn(void) { return 1; }\n")
      File.write(File.join(tmp_dir, "dup2.c"), "int clash_fn(void) { return 2; }\n")
      dup_cr = File.join(tmp_dir, "dup.cr")
      File.write(dup_cr, <<-CR)
        @[Link(sources: ["dup1.c", "dup2.c"])]
        lib LibClash
          fun clash_fn : Int32
        end
        puts LibClash.clash_fn
      CR
      dup_prog = Citrine::DslParser.new(dup_cr).parse(File.read(dup_cr))
      dup_cbc = Citrine::BytecodeCompiler.new(dup_cr).compile(dup_prog)
      expect_raises(Citrine::CompileError, /Duplicate strong C symbol definition 'clash_fn'/) do
        Citrine::ElfBuilder.build_default_runner_elf(dup_cbc, boot_screen: false)
      end
    ensure
      ENV["PATH"] = orig_path || ""
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end

  it "emits direct unchecked R5900 lw/sw/lbu/sb instructions for typed Pointer indexing when release_mode is enabled" do
    src = <<-CR
      p_w = Pointer(Int32).malloc(4)
      p_b = Pointer(UInt8).malloc(8)
      p_w[0] = 100
      p_w[1] = 250
      p_b[3] = 7_u8
      total = p_w[0] + p_w[1] + p_b[3].to_i32
      debug_puts "total=\#{total}"
    CR

    prog = Citrine::DslParser.new("release_ptr_spec.cr").parse(src)
    rel_comp = Citrine::BytecodeCompiler.new("release_ptr_spec.cr")
    rel_comp.release_mode = true
    rel_cbc = rel_comp.compile(prog)
    rel_elf = Citrine::ElfBuilder.build_default_runner_elf(rel_cbc, boot_screen: false)

    audit = Citrine::Debugger::Radare2Bridge.verify_elf_memory_map_bytes(rel_elf)
    audit.valid.should be_true

    dis = Citrine::Cradare2::R5900Disassembler.new(rel_elf)
    fn_sym = dis.symbols.find { |s| s.name == "__main__" } || dis.symbols.find { |s| s.name.includes?("fast_poke_and_sum") }
    fn_sym.should_not be_nil
    insns = dis.disassemble_at(fn_sym.not_nil!.name, (fn_sym.not_nil!.size // 4).to_i.clamp(16, 512))
    mnemonics = insns.map(&.mnemonic)
    mnemonics.should contain("sw")
    mnemonics.should contain("lw")
    mnemonics.should contain("sb")
    mnemonics.should contain("lbu")

    # Release pointer loads/stores must NOT call checked Citrine_Ptr* bounds subroutines
    formatted = insns.map(&.formatted).join("\n")
    formatted.should_not contain("Citrine_PtrGet")
    formatted.should_not contain("Citrine_PtrSet")
    formatted.should_not contain("Citrine_PtrRead")
    formatted.should_not contain("Citrine_PtrWrite")
  end
end
