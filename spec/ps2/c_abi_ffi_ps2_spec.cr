require "../spec_helper"
require "file_utils"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Hardware C-ABI & Freestanding C++17 Interop Suite" do
  it "executes C17, freestanding C++17, COP1 float/double shims, variadics, callbacks, exported funs, and FLAG_C_PINNED heap allocations on live R5900" do
    tmp_dir = File.join(Dir.tempdir, "citrine_ps2_c_abi_ffi_#{Random::Secure.hex(4)}")
    c_dir = File.join(tmp_dir, "c_src")
    Dir.mkdir_p(c_dir)

    begin
      File.write(File.join(c_dir, "ffi_suite.c"), <<-C)
        #include <stdint.h>
        #include <stddef.h>
        #include <stdlib.h>
        #include <string.h>
        #include <stdio.h>
        #include <stdarg.h>
        #include <math.h>

        int32_t g_c_counter = 10;
        static int32_t *s_pinned_buf = NULL;

        extern int32_t crystal_exported_triple_plus(int32_t a, int32_t b);

        /* 1. 7-argument MIPS O32 GPR ($a0..$a3) + stack (16($sp)..24($sp)) call */
        int32_t c_sum7_weighted(int32_t a, int32_t b, int32_t c, int32_t d, int32_t e, int32_t f, int32_t g) {
          g_c_counter += 1;
          return a + (b * 2) + (c * 3) + (d * 4) + (e * 5) + (f * 6) + (g * 7);
        }

        /* 2. 64-bit integer multiply & divide (__muldi3 / __divdi3) */
        int64_t c_mul_div_i64(int64_t x, int64_t y, int64_t div_by) {
          return (x * y) / div_by;
        }

        /* 3. MIPS O32 +single-float: ($f12, $f14) vs ($a0, $a1 when arg0 is integer!) */
        float c_f32_pair(float a, float b) {
          return sqrtf(a * a + b * b) + cosf(0.0f);
        }

        float c_int_then_f32(int32_t scale, float v) {
          return ((float)scale * v) + 0.5f;
        }

        /* 4. 64-bit double software IEEE-754 arithmetic & libm wrappers */
        double c_f64_poly(double x, double y) {
          return (x * x) + (y * 2.5) - 1.25;
        }

        /* 5. Variadic C function testing %d, %s, and Float32->Float64 default promotion */
        int32_t c_variadic_tag(char *out, uint32_t cap, const char *fmt, ...) {
          va_list ap;
          va_start(ap, fmt);
          int n = vsnprintf(out, (size_t)cap, fmt, ap);
          va_end(ap);
          return (int32_t)n;
        }

        /* 6. C-owned malloc pointer stored ONLY in C static `.c_bss` across Crystal GC cycles */
        void c_alloc_pinned_secret(int32_t seed) {
          s_pinned_buf = (int32_t *)malloc(16 * sizeof(int32_t));
          for (int i = 0; i < 16; ++i) {
            s_pinned_buf[i] = seed + (i * 11);
          }
          s_pinned_buf = (int32_t *)realloc(s_pinned_buf, 32 * sizeof(int32_t));
          s_pinned_buf[31] = 9001;
        }

        int32_t c_verify_and_free_pinned_secret(int32_t seed) {
          if (!s_pinned_buf) return -1;
          int32_t ok = (s_pinned_buf[0] == seed && s_pinned_buf[5] == (seed + 55) && s_pinned_buf[31] == 9001) ? 1 : 0;
          free(s_pinned_buf);
          s_pinned_buf = NULL;
          return ok;
        }

        /* 7. Callbacks, qsort + bsearch, C fn-ptr return, and calling exported Crystal fun */
        static int32_t c_internal_doubler(int32_t v) {
          return (v * 2) + 9;
        }

        typedef int32_t (*unary_fn_t)(int32_t);
        unary_fn_t c_get_doubler_fn(void) {
          return &c_internal_doubler;
        }

        int32_t c_invoke_closure(int32_t (*cb)(int32_t, int32_t), int32_t x, int32_t y) {
          return cb(x, y) + crystal_exported_triple_plus(x, y);
        }

        int32_t c_qsort_and_bsearch(int32_t *arr, uint32_t count, int32_t needle, int (*cmp)(const void *, const void *)) {
          qsort(arr, (size_t)count, sizeof(int32_t), cmp);
          int32_t *found = (int32_t *)bsearch(&needle, arr, (size_t)count, sizeof(int32_t), cmp);
          return found ? (int32_t)(found - arr) : -1;
        }
      C

      File.write(File.join(c_dir, "cpp_suite.h"), <<-C)
        #ifndef CPP_SUITE_H
        #define CPP_SUITE_H
        #include <stdint.h>
        #ifdef __cplusplus
        extern "C" {
        #endif

        int32_t cpp_init_array_canary(void);
        int32_t cpp_static_local_once(int32_t delta);
        void *cpp_accum_create(int32_t initial);
        int32_t cpp_accum_add(void *h, int32_t v);
        void cpp_accum_destroy(void *h);

        #ifdef __cplusplus
        }
        #endif
        #endif
      C

      File.write(File.join(c_dir, "cpp_suite.cpp"), <<-CPP)
        #include "cpp_suite.h"

        namespace {
        struct GlobalBootInit {
          int32_t tag;
          GlobalBootInit() : tag(0x294EE01) {}
        };
        GlobalBootInit g_boot;

        class BaseAccum {
        public:
          virtual ~BaseAccum() = default;
          virtual int32_t add(int32_t v) = 0;
        };

        class StepAccum final : public BaseAccum {
        public:
          explicit StepAccum(int32_t init) : total_(init) {}
          int32_t add(int32_t v) override {
            total_ += (v * 2);
            return total_;
          }
        private:
          int32_t total_;
        };
        }

        extern "C" int32_t cpp_init_array_canary(void) {
          return g_boot.tag;
        }

        extern "C" int32_t cpp_static_local_once(int32_t delta) {
          static int32_t s_once = 500;
          s_once += delta;
          return s_once;
        }

        extern "C" void *cpp_accum_create(int32_t initial) {
          return new StepAccum(initial);
        }

        extern "C" int32_t cpp_accum_add(void *h, int32_t v) {
          return static_cast<BaseAccum *>(h)->add(v);
        }

        extern "C" void cpp_accum_destroy(void *h) {
          delete static_cast<BaseAccum *>(h);
        }
      CPP

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        boot_screen false

        @[Link(sources: ["c_src/ffi_suite.c", "c_src/cpp_suite.cpp"], cflags: "-O2 -I c_src")]
        lib LibFfiPs2
          $g_c_counter : Int32

          fun sum7_weighted = c_sum7_weighted(a : Int32, b : Int32, c : Int32, d : Int32, e : Int32, f : Int32, g : Int32) : Int32
          fun mul_div_i64 = c_mul_div_i64(x : Int64, y : Int64, div_by : Int64) : Int64
          fun f32_pair = c_f32_pair(a : Float32, b : Float32) : Float32
          fun int_then_f32 = c_int_then_f32(scale : Int32, v : Float32) : Float32
          fun f64_poly = c_f64_poly(x : Float64, y : Float64) : Float64
          fun variadic_tag = c_variadic_tag(out : LibC::Char*, cap : UInt32, fmt : LibC::Char*, ...) : Int32
          fun alloc_pinned_secret = c_alloc_pinned_secret(seed : Int32) : Void
          fun verify_and_free_pinned_secret = c_verify_and_free_pinned_secret(seed : Int32) : Int32
          fun get_doubler_fn = c_get_doubler_fn : (Int32) -> Int32
          fun invoke_closure = c_invoke_closure(cb : (Int32, Int32) -> Int32, x : Int32, y : Int32) : Int32
          fun qsort_and_bsearch = c_qsort_and_bsearch(arr : Int32*, count : UInt32, needle : Int32, cmp : (Void*, Void*) -> Int32) : Int32

          fun cpp_canary = cpp_init_array_canary : Int32
          fun cpp_once = cpp_static_local_once(delta : Int32) : Int32
          fun cpp_create = cpp_accum_create(initial : Int32) : Void*
          fun cpp_add = cpp_accum_add(h : Void*, v : Int32) : Int32
          fun cpp_destroy = cpp_accum_destroy(h : Void*) : Void
        end

        fun crystal_exported_triple_plus = crystal_exported_triple_plus(a : Int32, b : Int32) : Int32
          (a * 3) + b
        end

        Test.init("c_abi_ffi_ps2")

        # 1. Extern global + 7-arg stack passing
        Test.assert_equal(10, LibFfiPs2.g_c_counter, "initial extern $g_c_counter")
        s7 = LibFfiPs2.sum7_weighted(1, 2, 3, 4, 5, 6, 7)
        Test.assert_equal(140, s7, "7-arg O32 GPR + stack weighted sum")
        Test.assert_equal(11, LibFfiPs2.g_c_counter, "mutated extern $g_c_counter")
        LibFfiPs2.g_c_counter = 99
        Test.assert_equal(99, LibFfiPs2.g_c_counter, "Crystal write to extern $g_c_counter")

        # 2. 64-bit integer & float/double O32 ABI
        i64_res = LibFfiPs2.mul_div_i64(1_000_000_i64, -3_500_i64, 1_000_i64)
        Test.assert_equal(-3_500_000_i64, i64_res, "64-bit __muldi3 + __divdi3")

        f_pair = (LibFfiPs2.f32_pair(3.0_f32, 4.0_f32) * 100.0_f32).round.to_i
        Test.assert_equal(600, f_pair, "COP1 $f12/$f14 -> $f0 sqrtf+cosf")

        f_mixed = (LibFfiPs2.int_then_f32(6, 2.5_f32) * 10.0_f32).round.to_i
        Test.assert_equal(155, f_mixed, "O32 GPR-after-int float ($a0=int, $a1=float)")

        d_poly = (LibFfiPs2.f64_poly(3.0_f64, 4.0_f64) * 100.0_f64).round.to_i
        Test.assert_equal(1775, d_poly, "64-bit double software IEEE-754 __muldf3/__adddf3")

        # 3. Variadic C call with Float32 -> Float64 default promotion
        vbuf = Pointer(UInt8).malloc(64)
        LibFfiPs2.variadic_tag(vbuf.as(LibC::Char*), 64_u32, "EE-%s:%d:%.2f", "MIPS", 5900, 3.25_f32)
        Test.assert_equal("EE-MIPS:5900:3.25", String.new(vbuf.as(LibC::Char*)), "variadic vsnprintf + f32->f64 promotion")
        GC.free(vbuf.as(Void*))

        # 4. FLAG_C_PINNED heap survival across Crystal GC cycle when held ONLY in C `.c_bss`
        LibFfiPs2.alloc_pinned_secret(404)
        k = 0
        while k < 48
          _trash = "gc_churn_\#{k}"
          k += 1
        end
        GC.collect
        Test.assert_equal(1, LibFfiPs2.verify_and_free_pinned_secret(404), "FLAG_C_PINNED C malloc survives GC.collect")

        # 5. Callbacks: C fn ptr -> Crystal Proc, capturing closure -> C, exported fun, qsort + bsearch
        doubler = LibFfiPs2.get_doubler_fn
        Test.assert_equal(39, doubler.call(15), "C function pointer returned and called as Crystal Proc")

        captured_offset = 1000
        cb_res = LibFfiPs2.invoke_closure(->(x : Int32, y : Int32) : Int32 {
          captured_offset + (x * 10) + y
        }, 4, 7)
        # closure: 1047 + crystal_exported_triple_plus(4, 7)=19 => 1066
        Test.assert_equal(1066, cb_res, "capturing closure callback + exported Crystal fun")

        arr = Pointer(Int32).malloc(6)
        arr[0] = 88; arr[1] = 12; arr[2] = 54; arr[3] = 3; arr[4] = 71; arr[5] = 29
        idx54 = LibFfiPs2.qsort_and_bsearch(arr, 6_u32, 54, ->(pa : Void*, pb : Void*) : Int32 {
          pa.as(Int32*).value - pb.as(Int32*).value
        })
        Test.assert_equal(3, arr[0], "qsort ascending element 0")
        Test.assert_equal(88, arr[5], "qsort ascending element 5")
        Test.assert_equal(3, idx54, "bsearch located 54 at sorted index 3")
        GC.free(arr.as(Void*))

        # 6. Freestanding C++17 via extern "C" bridge header (.init_array, __cxa_guard, virtual new/delete)
        Test.assert_equal(0x294EE01, LibFfiPs2.cpp_canary, "C++ .init_array static constructor")
        Test.assert_equal(515, LibFfiPs2.cpp_once(15), "C++ static local __cxa_guard init")
        Test.assert_equal(520, LibFfiPs2.cpp_once(5), "C++ static local persists")

        acc0 = LibFfiPs2.cpp_create(100)
        Test.assert_equal(114, LibFfiPs2.cpp_add(acc0, 7), "C++ virtual method dispatch step 1")
        Test.assert_equal(134, LibFfiPs2.cpp_add(acc0, 10), "C++ virtual method dispatch step 2")
        LibFfiPs2.cpp_destroy(acc0)

        GC.collect
        warm = LibFfiPs2.cpp_create(0)
        LibFfiPs2.cpp_destroy(warm)
        used_before = GC.stats.heap_size - GC.stats.free_bytes
        cpp_loop_sum = 0
        iter = 0
        while iter < 32
          acc = LibFfiPs2.cpp_create(100)
          cpp_loop_sum += LibFfiPs2.cpp_add(acc, 7)
          cpp_loop_sum += LibFfiPs2.cpp_add(acc, 10)
          LibFfiPs2.cpp_destroy(acc)
          iter += 1
        end
        used_after = GC.stats.heap_size - GC.stats.free_bytes
        Test.assert_equal(32 * (114 + 134), cpp_loop_sum, "32x C++ virtual new/delete sum")
        Test.assert_equal(used_before, used_after, "zero leaked heap bytes across 32 C++ new/delete cycles")

        Test.close
      CR

      tc = Citrine::Spec::Ps2TestCase.new("c_abi_ffi_ps2")
      tc.target(main_cr)
      tc.boot_screen = false
      tc.enable_r2_elf_audit

      res = tc.run_and_verify(timeout: 8.seconds)
      res.should_verify_memory_map
      res.should_not_have_memory_faults
    ensure
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end
end
