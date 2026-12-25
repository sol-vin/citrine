# Citrine PS2 SDK — Crystal Language Parity & Runtime Architecture (`v0.1.97`)

## Executive Summary

Citrine compiles Crystal directly to native **PlayStation 2 Emotion Engine (MIPS R5900)** executables (`ELF` / bootable `ISO-9660`) using the 32-opcode `CBC2` bytecode pipeline (`src/citrine/compiler/`) and direct R5900 machine-code emitter (`src/citrine/iso/mips_compiler.cr`).

### Canonical Memory Map (`src/citrine/runtime/memory_map.cr`)

| Address Range | Size | Segment / Purpose |
| :--- | :---: | :--- |
| `0x00100000..0x0027FFFF` | 1.5 MB | `.text` Native MIPS R5900 Code & Tree-Shaken Subroutines |
| `0x002A0000..0x002AC1FF` | ~48.5 KB | `.bss` Static Class/Module Variables & Exception Unwind Regs (GC-Scanned) |
| `0x002B0000..0x002BFEFF` | ~64 KB | `.bss` Peripheral, FAT32, SMAP, GS Texture & SPU2 Audio Tables |
| `0x002BFF00..0x002BFFFF` | 256 B | OOM-Safe Hardware Panic Buffer |
| `0x002C0000..0x003DFFFF` | 1.125 MB | `.splash` Boot Screen Packet |
| `0x003E0000..0x003FFFFF` | 128 KB | Iterative GC Mark Worklist & Finalizer Queue |
| `0x00400000..0x0047FFFF` | 512 KB | Tier-1 Per-Frame Scratch Pool (O(1) V-Blank Rewind + Heap Promotion) |
| `0x00480000..0x004FFFFF` | 512 KB | `.pad` DualShock 2 & IOP SPU2 Bridge Runtime |
| `0x00500000..0x007FFFFF` | 3.0 MB | `.rodata` + `.data` Constants, Font/Digit Tables, NFAs |
| `0x00800000..0x009FFFFF` | 2.0 MB | GS GIF DMA Staging Buffer (Uncached Accelerated `0x30800000`) |
| `0x00A00000..0x01BFFFFF` | 18.0 MB | Managed GC Heap & VM Context Arenas (16B-Aligned Coalescing Free-List) |
| `0x01C00000..0x01CFFFFF` | 1.0 MB | Overflow Virtual Register Stack |
| `0x01D00000..0x01EFFFFF` | 2.0 MB | Cooperative Fiber Slots (`64 x 32 KB`) |
| `0x01F00000..0x01FFFFF0` | 1.0 MB | Main EE MIPS Stack (`0xBEEFCAFE` Bottom Canary) |
| `0x70000000..0x70003FFF` | 16 KB | EE Scratchpad RAM (`0xDEADBEEF` / `0xCAFEBABE` / `0xDEADC0DE` Canaries + Fast Register Window) |

---

## Implemented Crystal Feature Set (Phases 1–5 Complete)

- **Primitives & Numerics**: `Nil`, `Bool`, `Int32`, `UInt8`, `UInt16`, `UInt32`, `Float32`, `Char`, `Symbol`, `Enum`, `Int32?` sentinel nilables, checked division-by-zero exceptions.
- **Strings & Regex**: Constant-pool strings, `"#{...}"` interpolation, full string manipulation (`upcase`, `downcase`, `strip`, `chomp`, `split`, `replace`, `slice`, `to_i`, `to_f`, `byte_at`), and linear-time iterative Thompson NFA / Pike VM regular expressions (`/pattern/`, `=~`, `matches?`, `===`, `(...)` groups).
- **Collections**: `Array(T)`, `StaticArray(T, N)`, open-addressing `Hash(K, V)`, `Set(T)`, `Deque(T)`, `BitArray`, `Slice(T)` / `Bytes` (with base-chunk GC retention), `Range`, `Tuple`, `NamedTuple`, structural `==` / `!=`, and full `Enumerable` higher-order methods.
- **OOP, Generics & Type System**: `class`, single inheritance, `super`, polymorphic virtual dispatch, `struct` value semantics with `Citrine_PromoteScratchIfNeeded`, `module` (`include` / `extend`), `abstract`, `property`/`getter`/`setter`, `class_property`, multi-parameter method overloading, monomorphized user generics `Foo(T)`, `alias`, `is_a?`, `as`, `as?`, `responds_to?`, `typeof`, and `#finalize`.
- **Control Flow, Procs & Exceptions**: `if`/`unless`/`while`/`until`/`loop`, flow-sensitive nilable narrowing, `case/when`, exhaustive `case/in`, `yield`, `&block`, `Proc` closures with mutable local `Box` capture, and `begin`/`rescue`/`else`/`ensure`/`raise`.
- **Macros, Concurrency & PS2 Hardware**: `macro`, `{% for %}`, `{% if %}`, `record`, `inherited`/`included` hooks, cooperative `spawn`/`Fiber.yield`/`sleep`, `Channel(T)`, `select`, `Pointer(T)`, `pointerof`, `sizeof`/`alignof`/`offsetof`, inline MIPS `asm`, GS 2D/3D graphics, SPU2 audio, DualShock 2, Memory Card, FAT32 USB/HDD, CDVD/VFS, and SMAP UDP/TCP networking.
- **Debugging & Verification**: PCSX2 PINE IPC live memory inspection (`PineClient` + built-in GDB-RSP proxy for `radare2`), `citrine mem-check`, `citrine monitor`, `citrine inspect`, and automated `spec/ps2/` hardware regression suites.
