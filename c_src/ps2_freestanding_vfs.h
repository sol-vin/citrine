// =============================================================================
// Citrine PS2 Embedded Freestanding C17 & C++17 Header Virtual File System
// =============================================================================
// Mounted in-memory at `/__citrine_ps2_include` inside `citrine_cc_bridge.cpp`
// so embedded Clang 24 compiles C17 and freestanding C++17 directly to
// PlayStation 2 Emotion Engine MIPS R5900 (`mipsel-unknown-none-elf`, O32,
// 32-bit ILP32, Little-Endian) with ZERO external sysroot or host headers.
// =============================================================================

#ifndef CITRINE_PS2_FREESTANDING_VFS_H
#define CITRINE_PS2_FREESTANDING_VFS_H

#include <stddef.h>

struct CitrineVfsEntry {
  const char *virtual_path;
  const char *contents;
};

static const CitrineVfsEntry kCitrinePs2VfsHeaders[] = {
    // -------------------------------------------------------------------------
    // stddef.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stddef.h", R"CIT_HDR(
#pragma once
typedef __SIZE_TYPE__ size_t;
typedef __PTRDIFF_TYPE__ ptrdiff_t;
#ifndef __cplusplus
typedef __WCHAR_TYPE__ wchar_t;
#define NULL ((void *)0)
#else
#define NULL nullptr
namespace std {
  using ::size_t;
  using ::ptrdiff_t;
  typedef decltype(nullptr) nullptr_t;
}
#endif
typedef struct { long long __ll; long double __ld; } max_align_t;
#define offsetof(type, member) __builtin_offsetof(type, member)
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdbool.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdbool.h", R"CIT_HDR(
#pragma once
#ifndef __cplusplus
#define bool _Bool
#define true 1
#define false 0
#endif
#define __bool_true_false_are_defined 1
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdarg.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdarg.h", R"CIT_HDR(
#pragma once
typedef __builtin_va_list va_list;
#define va_start(ap, param) __builtin_va_start(ap, param)
#define va_end(ap)          __builtin_va_end(ap)
#define va_arg(ap, type)    __builtin_va_arg(ap, type)
#define va_copy(dest, src)  __builtin_va_copy(dest, src)
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdint.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdint.h", R"CIT_HDR(
#pragma once
typedef signed char        int8_t;
typedef unsigned char      uint8_t;
typedef short              int16_t;
typedef unsigned short     uint16_t;
typedef int                int32_t;
typedef unsigned int       uint32_t;
typedef long long          int64_t;
typedef unsigned long long uint64_t;

typedef int8_t   int_least8_t;
typedef uint8_t  uint_least8_t;
typedef int16_t  int_least16_t;
typedef uint16_t uint_least16_t;
typedef int32_t  int_least32_t;
typedef uint32_t uint_least32_t;
typedef int64_t  int_least64_t;
typedef uint64_t uint_least64_t;

typedef int8_t   int_fast8_t;
typedef uint8_t  uint_fast8_t;
typedef int32_t  int_fast16_t;
typedef uint32_t uint_fast16_t;
typedef int32_t  int_fast32_t;
typedef uint32_t uint_fast32_t;
typedef int64_t  int_fast64_t;
typedef uint64_t uint_fast64_t;

typedef __INTPTR_TYPE__  intptr_t;
typedef __UINTPTR_TYPE__ uintptr_t;
typedef long long          intmax_t;
typedef unsigned long long uintmax_t;

#define INT8_MIN   (-128)
#define INT8_MAX   127
#define UINT8_MAX  255U
#define INT16_MIN  (-32768)
#define INT16_MAX  32767
#define UINT16_MAX 65535U
#define INT32_MIN  (-2147483647 - 1)
#define INT32_MAX  2147483647
#define UINT32_MAX 4294967295U
#define INT64_MIN  (-9223372036854775807LL - 1LL)
#define INT64_MAX  9223372036854775807LL
#define UINT64_MAX 18446744073709551615ULL

#define INTPTR_MIN  INT32_MIN
#define INTPTR_MAX  INT32_MAX
#define UINTPTR_MAX UINT32_MAX
#define SIZE_MAX    UINT32_MAX
#define PTRDIFF_MIN INT32_MIN
#define PTRDIFF_MAX INT32_MAX

#define INT8_C(v)   (v)
#define UINT8_C(v)  (v##U)
#define INT16_C(v)  (v)
#define UINT16_C(v) (v##U)
#define INT32_C(v)  (v)
#define UINT32_C(v) (v##U)
#define INT64_C(v)  (v##LL)
#define UINT64_C(v) (v##ULL)
#define INTMAX_C(v) (v##LL)
#define UINTMAX_C(v)(v##ULL)
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // inttypes.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/inttypes.h", R"CIT_HDR(
#pragma once
#include <stdint.h>
#define PRId8  "d"
#define PRId16 "d"
#define PRId32 "d"
#define PRId64 "lld"
#define PRIu8  "u"
#define PRIu16 "u"
#define PRIu32 "u"
#define PRIu64 "llu"
#define PRIx8  "x"
#define PRIx16 "x"
#define PRIx32 "x"
#define PRIx64 "llx"
#define PRIX8  "X"
#define PRIX16 "X"
#define PRIX32 "X"
#define PRIX64 "llX"
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // limits.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/limits.h", R"CIT_HDR(
#pragma once
#define CHAR_BIT   8
#define SCHAR_MIN  (-128)
#define SCHAR_MAX  127
#define UCHAR_MAX  255
#define CHAR_MIN   SCHAR_MIN
#define CHAR_MAX   SCHAR_MAX
#define SHRT_MIN   (-32768)
#define SHRT_MAX   32767
#define USHRT_MAX  65535
#define INT_MIN    (-2147483647 - 1)
#define INT_MAX    2147483647
#define UINT_MAX   4294967295U
#define LONG_MIN   INT_MIN
#define LONG_MAX   INT_MAX
#define ULONG_MAX  UINT_MAX
#define LLONG_MIN  (-9223372036854775807LL - 1LL)
#define LLONG_MAX  9223372036854775807LL
#define ULLONG_MAX 18446744073709551615ULL
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // float.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/float.h", R"CIT_HDR(
#pragma once
#define FLT_RADIX      2
#define FLT_MANT_DIG   24
#define FLT_DIG        6
#define FLT_EPSILON    1.19209290e-07F
#define FLT_MIN        1.17549435e-38F
#define FLT_MAX        3.40282347e+38F
#define FLT_MIN_EXP    (-125)
#define FLT_MAX_EXP    128
#define DBL_MANT_DIG   53
#define DBL_DIG        15
#define DBL_EPSILON    2.2204460492503131e-16
#define DBL_MIN        2.2250738585072014e-308
#define DBL_MAX        1.7976931348623157e+308
#define DBL_MIN_EXP    (-1021)
#define DBL_MAX_EXP    1024
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // iso646.h & sys/types.h & errno.h & assert.h & ctype.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/iso646.h", R"CIT_HDR(
#pragma once
#ifndef __cplusplus
#define and &&
#define or  ||
#define not !
#define xor ^
#endif
)CIT_HDR"},

    {"/__citrine_ps2_include/sys/types.h", R"CIT_HDR(
#pragma once
#include <stddef.h>
#include <stdint.h>
typedef int32_t ssize_t;
typedef int32_t off_t;
)CIT_HDR"},

    {"/__citrine_ps2_include/errno.h", R"CIT_HDR(
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
int *__errno_location(void);
#define errno (*__errno_location())
#define EDOM   33
#define ERANGE 34
#define EINVAL 22
#define ENOMEM 12
#define ENOENT 2
#ifdef __cplusplus
}
#endif
)CIT_HDR"},

    {"/__citrine_ps2_include/assert.h", R"CIT_HDR(
#pragma once
#undef assert
#ifdef NDEBUG
#define assert(expr) ((void)0)
#else
#define assert(expr) ((expr) ? (void)0 : __builtin_trap())
#endif
)CIT_HDR"},

    {"/__citrine_ps2_include/ctype.h", R"CIT_HDR(
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
static inline int isdigit(int c) { return c >= '0' && c <= '9'; }
static inline int isspace(int c) { return c == ' ' || (c >= '\t' && c <= '\r'); }
static inline int isupper(int c) { return c >= 'A' && c <= 'Z'; }
static inline int islower(int c) { return c >= 'a' && c <= 'z'; }
static inline int isalpha(int c) { return isupper(c) || islower(c); }
static inline int isalnum(int c) { return isalpha(c) || isdigit(c); }
static inline int isxdigit(int c) { return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'); }
static inline int tolower(int c) { return isupper(c) ? (c - 'A' + 'a') : c; }
static inline int toupper(int c) { return islower(c) ? (c - 'a' + 'A') : c; }
#ifdef __cplusplus
}
#endif
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdlib.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdlib.h", R"CIT_HDR(
#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

#define EXIT_SUCCESS 0
#define EXIT_FAILURE 1
#define RAND_MAX     0x7fffffff

void *malloc(size_t size);
void  free(void *ptr);
void *calloc(size_t nmemb, size_t size);
void *realloc(void *ptr, size_t size);
void *aligned_alloc(size_t alignment, size_t size);
int   posix_memalign(void **memptr, size_t alignment, size_t size);

int   rand(void);
void  srand(unsigned int seed);

int       abs(int x);
long      labs(long x);
static inline long long llabs(long long x) { return x < 0 ? -x : x; }

int                atoi(const char *nptr);
long               atol(const char *nptr);
double             atof(const char *nptr);
long               strtol(const char *nptr, char **endptr, int base);
unsigned long      strtoul(const char *nptr, char **endptr, int base);
long long          strtoll(const char *nptr, char **endptr, int base);
unsigned long long strtoull(const char *nptr, char **endptr, int base);
float              strtof(const char *nptr, char **endptr);
double             strtod(const char *nptr, char **endptr);

void  qsort(void *base, size_t nmemb, size_t size, int (*compar)(const void *, const void *));
void *bsearch(const void *key, const void *base, size_t nmemb, size_t size, int (*compar)(const void *, const void *));

void abort(void);
void exit(int status);

#ifdef __cplusplus
}
#endif
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // string.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/string.h", R"CIT_HDR(
#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

void  *memcpy(void *dst, const void *src, size_t n);
void  *memmove(void *dst, const void *src, size_t n);
void  *memset(void *s, int c, size_t n);
int    memcmp(const void *s1, const void *s2, size_t n);
void  *memchr(const void *s, int c, size_t n);

size_t strlen(const char *s);
char  *strcpy(char *dst, const char *src);
char  *strncpy(char *dst, const char *src, size_t n);
char  *strcat(char *dst, const char *src);
char  *strncat(char *dst, const char *src, size_t n);
int    strcmp(const char *s1, const char *s2);
int    strncmp(const char *s1, const char *s2, size_t n);
char  *strchr(const char *s, int c);
char  *strrchr(const char *s, int c);
char  *strstr(const char *haystack, const char *needle);

#ifdef __cplusplus
}
#endif
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdio.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdio.h", R"CIT_HDR(
#pragma once
#include <stddef.h>
#include <stdarg.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct __CitrineFILE FILE;
#define EOF (-1)
#define SEEK_SET 0
#define SEEK_CUR 1
#define SEEK_END 2

FILE *__citrine_stdio_stream(int fd);
#define stdin  (__citrine_stdio_stream(0))
#define stdout (__citrine_stdio_stream(1))
#define stderr (__citrine_stdio_stream(2))

FILE  *fopen(const char *pathname, const char *mode);
int    fclose(FILE *stream);
size_t fread(void *ptr, size_t size, size_t nmemb, FILE *stream);
size_t fwrite(const void *ptr, size_t size, size_t nmemb, FILE *stream);
int    fseek(FILE *stream, long offset, int whence);
long   ftell(FILE *stream);
void   rewind(FILE *stream);
int    fflush(FILE *stream);
int    feof(FILE *stream);
int    ferror(FILE *stream);

int    fgetc(FILE *stream);
int    fputc(int c, FILE *stream);
char  *fgets(char *s, int size, FILE *stream);
int    fputs(const char *s, FILE *stream);
int    putchar(int c);
int    puts(const char *s);

int    printf(const char *fmt, ...);
int    fprintf(FILE *stream, const char *fmt, ...);
int    vfprintf(FILE *stream, const char *fmt, va_list ap);
int    snprintf(char *str, size_t size, const char *fmt, ...);
int    vsnprintf(char *str, size_t size, const char *fmt, va_list ap);
int    sprintf(char *str, const char *fmt, ...);
int    fscanf(FILE *stream, const char *fmt, ...);
int    sscanf(const char *str, const char *fmt, ...);

#ifdef __cplusplus
}
#endif
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // stdatomic.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/stdatomic.h", R"CIT_HDR(
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef enum memory_order {
  memory_order_relaxed = __ATOMIC_RELAXED,
  memory_order_consume = __ATOMIC_CONSUME,
  memory_order_acquire = __ATOMIC_ACQUIRE,
  memory_order_release = __ATOMIC_RELEASE,
  memory_order_acq_rel = __ATOMIC_ACQ_REL,
  memory_order_seq_cst = __ATOMIC_SEQ_CST
} memory_order;

typedef _Atomic(_Bool)              atomic_bool;
typedef _Atomic(char)               atomic_char;
typedef _Atomic(signed char)        atomic_schar;
typedef _Atomic(unsigned char)      atomic_uchar;
typedef _Atomic(short)              atomic_short;
typedef _Atomic(unsigned short)     atomic_ushort;
typedef _Atomic(int)                atomic_int;
typedef _Atomic(unsigned int)       atomic_uint;
typedef _Atomic(long)               atomic_long;
typedef _Atomic(unsigned long)      atomic_ulong;
typedef _Atomic(long long)          atomic_llong;
typedef _Atomic(unsigned long long) atomic_ullong;
typedef _Atomic(intptr_t)           atomic_intptr_t;
typedef _Atomic(uintptr_t)          atomic_uintptr_t;
typedef _Atomic(size_t)             atomic_size_t;
typedef _Atomic(ptrdiff_t)          atomic_ptrdiff_t;

#define ATOMIC_VAR_INIT(value) (value)
#define atomic_init(obj, value) __c11_atomic_init(obj, value)
#define atomic_thread_fence(order) __c11_atomic_thread_fence(order)
#define atomic_signal_fence(order) __c11_atomic_signal_fence(order)
#define atomic_store(object, desired) __c11_atomic_store(object, desired, __ATOMIC_SEQ_CST)
#define atomic_store_explicit __c11_atomic_store
#define atomic_load(object) __c11_atomic_load(object, __ATOMIC_SEQ_CST)
#define atomic_load_explicit __c11_atomic_load
#define atomic_exchange(object, desired) __c11_atomic_exchange(object, desired, __ATOMIC_SEQ_CST)
#define atomic_exchange_explicit __c11_atomic_exchange
#define atomic_compare_exchange_strong(object, expected, desired) \
  __c11_atomic_compare_exchange_strong(object, expected, desired, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)
#define atomic_compare_exchange_strong_explicit __c11_atomic_compare_exchange_strong
#define atomic_compare_exchange_weak(object, expected, desired) \
  __c11_atomic_compare_exchange_weak(object, expected, desired, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)
#define atomic_compare_exchange_weak_explicit __c11_atomic_compare_exchange_weak
#define atomic_fetch_add(object, operand) __c11_atomic_fetch_add(object, operand, __ATOMIC_SEQ_CST)
#define atomic_fetch_add_explicit __c11_atomic_fetch_add
#define atomic_fetch_sub(object, operand) __c11_atomic_fetch_sub(object, operand, __ATOMIC_SEQ_CST)
#define atomic_fetch_sub_explicit __c11_atomic_fetch_sub
#define atomic_fetch_or(object, operand) __c11_atomic_fetch_or(object, operand, __ATOMIC_SEQ_CST)
#define atomic_fetch_or_explicit __c11_atomic_fetch_or
#define atomic_fetch_xor(object, operand) __c11_atomic_fetch_xor(object, operand, __ATOMIC_SEQ_CST)
#define atomic_fetch_xor_explicit __c11_atomic_fetch_xor
#define atomic_fetch_and(object, operand) __c11_atomic_fetch_and(object, operand, __ATOMIC_SEQ_CST)
#define atomic_fetch_and_explicit __c11_atomic_fetch_and
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // math.h
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/math.h", R"CIT_HDR(
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#ifndef M_PI
#define M_PI   3.14159265358979323846
#endif
#ifndef M_PI_2
#define M_PI_2 1.57079632679489661923
#endif
#ifndef M_E
#define M_E    2.71828182845904523536
#endif

#define HUGE_VAL  (__builtin_huge_val())
#define HUGE_VALF (__builtin_huge_valf())
#define INFINITY  (__builtin_inff())
#define NAN       (__builtin_nanf(""))

/* Bit-exact IEEE-754 classification helpers (accurate even under -ffinite-math-only) */
static inline int __citrine_isnanf(float x) {
  union { float f; uint32_t u; } v = { x };
  return (v.u & 0x7fffffffU) > 0x7f800000U;
}
static inline int __citrine_isnand(double x) {
  union { double d; uint64_t u; } v = { x };
  return (v.u & 0x7fffffffffffffffULL) > 0x7ff0000000000000ULL;
}
static inline int __citrine_isinff(float x) {
  union { float f; uint32_t u; } v = { x };
  return (v.u & 0x7fffffffU) == 0x7f800000U;
}
static inline int __citrine_isinfd(double x) {
  union { double d; uint64_t u; } v = { x };
  return (v.u & 0x7fffffffffffffffULL) == 0x7ff0000000000000ULL;
}
static inline int __citrine_isfinitef(float x) {
  union { float f; uint32_t u; } v = { x };
  return (v.u & 0x7f800000U) != 0x7f800000U;
}
static inline int __citrine_isfinited(double x) {
  union { double d; uint64_t u; } v = { x };
  return (v.u & 0x7ff0000000000000ULL) != 0x7ff0000000000000ULL;
}
static inline int __citrine_signbitf(float x) {
  union { float f; uint32_t u; } v = { x };
  return (int)(v.u >> 31);
}
static inline int __citrine_signbitd(double x) {
  union { double d; uint64_t u; } v = { x };
  return (int)(v.u >> 63);
}

#ifndef __cplusplus
#define isnan(x)    _Generic((x), float: __citrine_isnanf, default: __citrine_isnand)(x)
#define isinf(x)    _Generic((x), float: __citrine_isinff, default: __citrine_isinfd)(x)
#define isfinite(x) _Generic((x), float: __citrine_isfinitef, default: __citrine_isfinited)(x)
#define signbit(x)  _Generic((x), float: __citrine_signbitf, default: __citrine_signbitd)(x)
#endif

float  sinf(float x);
float  cosf(float x);
float  tanf(float x);
float  asinf(float x);
float  acosf(float x);
float  atanf(float x);
float  atan2f(float y, float x);
float  sqrtf(float x);
float  cbrtf(float x);
float  hypotf(float x, float y);
float  fabsf(float x);
float  copysignf(float x, float y);
float  truncf(float x);
float  floorf(float x);
float  ceilf(float x);
float  roundf(float x);
float  fmodf(float x, float y);
float  remainderf(float x, float y);
float  fmaf(float x, float y, float z);
float  fminf(float x, float y);
float  fmaxf(float x, float y);
float  powf(float x, float y);
float  expf(float x);
float  exp2f(float x);
float  logf(float x);
float  log2f(float x);
float  log10f(float x);
float  ldexpf(float x, int exp);
float  frexpf(float x, int *exp);

double sin(double x);
double cos(double x);
double tan(double x);
double asin(double x);
double acos(double x);
double atan(double x);
double atan2(double y, double x);
double sqrt(double x);
double cbrt(double x);
double hypot(double x, double y);
double fabs(double x);
double copysign(double x, double y);
double trunc(double x);
double floor(double x);
double ceil(double x);
double round(double x);
double fmod(double x, double y);
double remainder(double x, double y);
double fma(double x, double y, double z);
double fmin(double x, double y);
double fmax(double x, double y);
double pow(double x, double y);
double exp(double x);
double exp2(double x);
double log(double x);
double log2(double x);
double log10(double x);
double ldexp(double x, int exp);
double frexp(double x, int *exp);

#ifdef __cplusplus
}
inline bool isnan(float x) { return __citrine_isnanf(x) != 0; }
inline bool isnan(double x) { return __citrine_isnand(x) != 0; }
inline bool isinf(float x) { return __citrine_isinff(x) != 0; }
inline bool isinf(double x) { return __citrine_isinfd(x) != 0; }
inline bool isfinite(float x) { return __citrine_isfinitef(x) != 0; }
inline bool isfinite(double x) { return __citrine_isfinited(x) != 0; }
inline bool signbit(float x) { return __citrine_signbitf(x) != 0; }
inline bool signbit(double x) { return __citrine_signbitd(x) != 0; }
#endif
)CIT_HDR"},

    // -------------------------------------------------------------------------
    // Freestanding C++17 Standard Wrapper Headers
    // -------------------------------------------------------------------------
    {"/__citrine_ps2_include/cstddef", R"CIT_HDR(
#pragma once
#include <stddef.h>
)CIT_HDR"},

    {"/__citrine_ps2_include/cstdint", R"CIT_HDR(
#pragma once
#include <stdint.h>
namespace std {
  using ::int8_t;   using ::uint8_t;
  using ::int16_t;  using ::uint16_t;
  using ::int32_t;  using ::uint32_t;
  using ::int64_t;  using ::uint64_t;
  using ::intptr_t; using ::uintptr_t;
  using ::intmax_t; using ::uintmax_t;
}
)CIT_HDR"},

    {"/__citrine_ps2_include/cstdlib", R"CIT_HDR(
#pragma once
#include <stdlib.h>
namespace std {
  using ::size_t;
  using ::malloc;  using ::free;   using ::calloc;  using ::realloc;  using ::aligned_alloc;
  using ::rand;    using ::srand;
  using ::abs;     using ::labs;   using ::llabs;
  using ::atoi;    using ::atol;   using ::atof;
  using ::strtol;  using ::strtoul; using ::strtoll; using ::strtoull;
  using ::strtof;  using ::strtod;
  using ::qsort;   using ::bsearch;
  using ::abort;   using ::exit;
}
)CIT_HDR"},

    {"/__citrine_ps2_include/cstring", R"CIT_HDR(
#pragma once
#include <string.h>
namespace std {
  using ::size_t;
  using ::memcpy;  using ::memmove; using ::memset;  using ::memcmp; using ::memchr;
  using ::strlen;  using ::strcpy;  using ::strncpy; using ::strcat; using ::strncat;
  using ::strcmp;  using ::strncmp; using ::strchr;  using ::strrchr; using ::strstr;
}
)CIT_HDR"},

    {"/__citrine_ps2_include/cstdio", R"CIT_HDR(
#pragma once
#include <stdio.h>
namespace std {
  using ::FILE;
  using ::fopen;   using ::fclose;  using ::fread;   using ::fwrite;
  using ::fseek;   using ::ftell;   using ::rewind;  using ::fflush;
  using ::feof;    using ::ferror;  using ::fgetc;   using ::fputc;
  using ::fgets;   using ::fputs;   using ::putchar; using ::puts;
  using ::printf;  using ::fprintf; using ::vfprintf;
  using ::snprintf; using ::vsnprintf; using ::sprintf;
  using ::fscanf;  using ::sscanf;
}
)CIT_HDR"},

    {"/__citrine_ps2_include/cmath", R"CIT_HDR(
#pragma once
#include <math.h>
namespace std {
  using ::isnan;  using ::isinf;  using ::isfinite; using ::signbit;
  using ::sinf;   using ::cosf;   using ::tanf;   using ::atan2f;
  using ::asinf;  using ::acosf;  using ::atanf;
  using ::sqrtf;  using ::cbrtf;  using ::hypotf;
  using ::fabsf;  using ::copysignf; using ::truncf; using ::floorf; using ::ceilf; using ::roundf;
  using ::fmodf;  using ::remainderf; using ::fmaf; using ::fminf; using ::fmaxf;
  using ::powf;   using ::expf;   using ::exp2f;  using ::logf;   using ::log2f; using ::log10f;
  using ::ldexpf; using ::frexpf;
  using ::sin;    using ::cos;    using ::tan;    using ::atan2;
  using ::asin;   using ::acos;   using ::atan;
  using ::sqrt;   using ::cbrt;   using ::hypot;
  using ::fabs;   using ::copysign; using ::trunc; using ::floor;  using ::ceil;   using ::round;
  using ::fmod;   using ::remainder; using ::fma; using ::fmin;   using ::fmax;
  using ::pow;    using ::exp;    using ::exp2;   using ::log;    using ::log2;  using ::log10;
  using ::ldexp;  using ::frexp;

  inline float abs(float x) { return ::fabsf(x); }
  inline double abs(double x) { return ::fabs(x); }
}
)CIT_HDR"},

    {"/__citrine_ps2_include/climits", R"CIT_HDR(
#pragma once
#include <limits.h>
)CIT_HDR"},

    {"/__citrine_ps2_include/cfloat", R"CIT_HDR(
#pragma once
#include <float.h>
)CIT_HDR"},

    {"/__citrine_ps2_include/cassert", R"CIT_HDR(
#pragma once
#include <assert.h>
)CIT_HDR"},

    {"/__citrine_ps2_include/cctype", R"CIT_HDR(
#pragma once
#include <ctype.h>
)CIT_HDR"},

    {"/__citrine_ps2_include/cstdarg", R"CIT_HDR(
#pragma once
#include <stdarg.h>
namespace std { using ::va_list; }
)CIT_HDR"},

    {"/__citrine_ps2_include/new", R"CIT_HDR(
#pragma once
#include <stddef.h>
namespace std {
  struct nothrow_t { explicit nothrow_t() = default; };
  extern const nothrow_t nothrow;
}
void *operator new(size_t size);
void *operator new[](size_t size);
void  operator delete(void *ptr) noexcept;
void  operator delete[](void *ptr) noexcept;
void  operator delete(void *ptr, size_t size) noexcept;
void  operator delete[](void *ptr, size_t size) noexcept;
inline void *operator new(size_t, void *p) noexcept { return p; }
inline void *operator new[](size_t, void *p) noexcept { return p; }
inline void  operator delete(void *, void *) noexcept {}
inline void  operator delete[](void *, void *) noexcept {}
)CIT_HDR"},

    {"/__citrine_ps2_include/type_traits", R"CIT_HDR(
#pragma once
#include <cstddef>
namespace std {
  template <class T, T v>
  struct integral_constant {
    static constexpr T value = v;
    using value_type = T;
    using type = integral_constant;
    constexpr operator value_type() const noexcept { return value; }
  };
  using true_type  = integral_constant<bool, true>;
  using false_type = integral_constant<bool, false>;

  template <bool B, class T = void> struct enable_if {};
  template <class T> struct enable_if<true, T> { using type = T; };
  template <bool B, class T = void> using enable_if_t = typename enable_if<B, T>::type;

  template <bool B, class T, class F> struct conditional { using type = T; };
  template <class T, class F> struct conditional<false, T, F> { using type = F; };
  template <bool B, class T, class F> using conditional_t = typename conditional<B, T, F>::type;

  template <class T, class U> struct is_same : false_type {};
  template <class T> struct is_same<T, T> : true_type {};
  template <class T, class U> inline constexpr bool is_same_v = is_same<T, U>::value;

  template <class T> struct remove_reference { using type = T; };
  template <class T> struct remove_reference<T &> { using type = T; };
  template <class T> struct remove_reference<T &&> { using type = T; };
  template <class T> using remove_reference_t = typename remove_reference<T>::type;

  template <class T> struct remove_const { using type = T; };
  template <class T> struct remove_const<const T> { using type = T; };
  template <class T> using remove_const_t = typename remove_const<T>::type;
}
)CIT_HDR"},

    {"/__citrine_ps2_include/utility", R"CIT_HDR(
#pragma once
#include <type_traits>
namespace std {
  template <class T>
  constexpr remove_reference_t<T> &&move(T &&t) noexcept {
    return static_cast<remove_reference_t<T> &&>(t);
  }
  template <class T>
  constexpr T &&forward(remove_reference_t<T> &t) noexcept {
    return static_cast<T &&>(t);
  }
  template <class T>
  constexpr void swap(T &a, T &b) noexcept {
    T tmp = move(a);
    a = move(b);
    b = move(tmp);
  }
  template <class T1, class T2>
  struct pair {
    T1 first;
    T2 second;
  };
}
)CIT_HDR"},

    {"/__citrine_ps2_include/initializer_list", R"CIT_HDR(
#pragma once
#include <cstddef>
namespace std {
  template <class E>
  class initializer_list {
    const E *begin_;
    size_t   size_;
    constexpr initializer_list(const E *b, size_t s) noexcept : begin_(b), size_(s) {}
  public:
    using value_type      = E;
    using reference       = const E &;
    using const_reference = const E &;
    using size_type       = size_t;
    using iterator        = const E *;
    using const_iterator  = const E *;
    constexpr initializer_list() noexcept : begin_(nullptr), size_(0) {}
    constexpr size_t   size()  const noexcept { return size_; }
    constexpr const E *begin() const noexcept { return begin_; }
    constexpr const E *end()   const noexcept { return begin_ + size_; }
  };
}
)CIT_HDR"},

    {"/__citrine_ps2_include/algorithm", R"CIT_HDR(
#pragma once
namespace std {
  template <class T> constexpr const T &min(const T &a, const T &b) { return (b < a) ? b : a; }
  template <class T> constexpr const T &max(const T &a, const T &b) { return (a < b) ? b : a; }
  template <class T> constexpr const T &clamp(const T &v, const T &lo, const T &hi) {
    return (v < lo) ? lo : ((hi < v) ? hi : v);
  }
  template <class FwdIt, class T>
  void fill(FwdIt first, FwdIt last, const T &value) {
    for (; first != last; ++first) *first = value;
  }
}
)CIT_HDR"},
};

static constexpr size_t kCitrinePs2VfsHeaderCount =
    sizeof(kCitrinePs2VfsHeaders) / sizeof(kCitrinePs2VfsHeaders[0]);

#endif // CITRINE_PS2_FREESTANDING_VFS_H
