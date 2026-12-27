# Memory & Garbage Collection Guide (`Citrine` on PlayStation 2)

Citrine is designed so **ordinary Crystal developers never need `Pointer.malloc` or `GC.free`** to build full 3D PlayStation 2 games running at locked 60 FPS inside 32 MB of EE RAM.

---

## 1. GC-First Programming Model

Write normal, idiomatic Crystal:

- **`class` instances** (`Player`, `Enemy`, `GameState`, `RoomScene`): Allocated on the managed heap and automatically traced by the incremental V-Blank mark-sweep collector.
- **`struct` values** (`Vector3`, `Color`, `Bird`, `Particle`, `SpriteProp`): Stack/Scratch value types with automatic Scratch-to-Heap promotion and value-copy isolation.
- **Collections** (`Array(T)`, `Hash(K, V)`, `Bytes` / `Slice(UInt8)`): 100% GC-managed backing buffers. You can freely store `Array(MyStruct)`, `Array(MyClass)`, or `Hash(String, Texture)` on classes without manual freeing.
- **Engine Resource Wrappers** (`Texture`, `Font`, `Model`, `Sound`, `CollisionWorld3D`, `RigidSpherePool`, `ParticleEmitter3D`, `VerletPool`): Include `#finalize` safety nets and automatic `:room` / overlay arena teardown.

---

## 2. How User-Defined `struct`s Work

By default, every user-defined `struct` in Citrine behaves like a genuine Crystal value type while staying zero-pause on PS2 hardware:

1. **Fast Tier-1 Scratch Allocation (2 CPU cycles)**:
   Temporary structs created during a frame (`pos = a + b`, `hit = world.raycast(...)`) allocate from the 256 KB Per-Frame Scratch Pool (`0x00400000`), which rewinds in $O(1)$ at `Citrine.end_drawing`.
2. **Automatic Scratch-to-Heap Promotion**:
   Whenever a `struct` is stored into an instance variable (`@hero = Hero.new`), class variable (`@@config`), `Array(MyStruct)`, or `Hash(K, MyStruct)`, the runtime's write barrier (`Citrine_PromoteScratchValue`) transparently promotes it onto the GC-managed heap (`FLAG_IS_STRUCT`).
3. **Value-Copy Isolation**:
   Assigning one struct variable or property to another (`copy = @hero`, `b = a`, `squad << template`) clones the struct fields so mutating `copy.hp -= 10` never mutates `@hero.hp`.
4. **Zero-Allocation In-Place `Array(Struct)` Element Mutation**:
   Mutating a struct element directly inside an array:
   ```crystal
   @birds[i].x += vx * dt
   @birds[i].state = BirdState::FlyAway
   ```
   updates the existing heap struct slot **in-place with 0 bytes of heap allocation**, giving `Array(Struct)` the ergonomics of Crystal and the zero-churn speed of a flat C struct array.

### Opt-In `@[ScratchOnly]` Enforcement

For ultra-hot inner-loop temporaries that you explicitly want the compiler to forbid from ever escaping to `@ivar` or collections, annotate the struct with `@[ScratchOnly]`:

```crystal
@[ScratchOnly]
struct FrameRaySample
  property dist : Float32
  property nx : Float32
  property ny : Float32

  def initialize(@dist : Float32, @nx : Float32, @ny : Float32)
  end
end
```

Attempting to store a `@[ScratchOnly]` struct in `@field` or `Array(FrameRaySample)` raises a clear compile-time error.

---

## 3. The 4-Tier Console Memory Architecture Under the Hood

| Tier | Region / Mechanism | Purpose | Reclamation |
| :--- | :--- | :--- | :--- |
| **Tier 1** | **Per-Frame Scratch Pool** (`256 KB @ 0x00400000`) | Frame-local strings (`"HP: #{hp}"`), math temporaries, non-escaping structs | $O(1)$ bump-pointer reset at `Citrine.end_drawing` (2 CPU cycles) |
| **Tier 2** | **Scene Arenas & `COV1` Overlays** (`:room` VRAM, SPU2 SFX `0x4001..0x4040`, Overlay Code) | Per-level textures, 3D models, `.vag` sound effects, compiled room code | $O(1)$ hardware watermark restore on `Citrine::Overlay.unload` / `make_vm_context` exit |
| **Tier 3** | **Incremental V-Blank Mark-Sweep GC** | Standard Crystal `class` instances, promoted `struct`s, `Array`, `Hash`, `Bytes` | Traces SPRAM registers, globals, fibers, and overlay state during VSync wait |
| **Tier 4** | **Low-Level FFI / Hardware Buffers** *(Engine Internals Only)* | Custom binary codecs or IOP DMA buffers | Wrapped inside stdlib classes (`Bytes`, `Citrine::FS.read_bytes`, `BinaryReader`) |

---

## 4. Inspecting Live Memory Telemetry

Use `Citrine::System` (`require "citrine/system"`) in-game or `citrine profile` / `citrine mem-check` from the CLI:

```crystal
require "citrine"
require "citrine/system"

live_kb = Citrine::System.live_heap_bytes // 1024
vram_kb = Citrine::System.vram_free_kb
spu_kb  = Citrine::System.spu_free_kb
work_ms = Citrine::System.work_time_ms
```
