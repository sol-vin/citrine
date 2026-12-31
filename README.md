<p align="center">
  <img src="logo.png" alt="Citrine PS2 SDK" width="220" />
</p>

<h1 align="center">Citrine</h1>

<p align="center">
  <strong>GC-First Crystal Compiler, Virtual Machine &amp; 2D/3D Game SDK for Sony PlayStation 2</strong>
</p>

<p align="center">
  <a href="https://github.com/sol-vin/citrine/actions/workflows/ci.yml"><img src="https://github.com/sol-vin/citrine/actions/workflows/ci.yml/badge.svg" alt="Citrine CI" /></a>
  <a href="https://sol-vin.github.io/citrine/studio/"><img src="https://img.shields.io/badge/Launch-Citrine%20Web%20Studio-00d084?logo=webassembly" alt="Launch Citrine Web Studio" /></a>
  <a href="https://opensource.org/licenses/MIT"><img src="https://img.shields.io/badge/License-MIT-yellow.svg" alt="License: MIT" /></a>
  <a href="https://crystal-lang.org/"><img src="https://img.shields.io/badge/Crystal-%3E%3D1.10.0-black?logo=crystal" alt="Crystal" /></a>
  <a href="https://github.com/sol-vin/citrine"><img src="https://img.shields.io/badge/Target-PS2%20EE%20R5900-blue?logo=playstation" alt="Target: PS2 EE R5900" /></a>
</p>

---

## Citrine Web Studio (100% Client-Side PlayStation 2 Web IDE)

**[Launch Citrine Web Studio (`sol-vin.github.io/citrine/studio/`)](https://sol-vin.github.io/citrine/studio/)** — write PlayStation 2 games in Crystal, convert 3D models (`.glb`/`.gltf`/`.obj`/`.fbx`/`.dae`/`.stl`), pan-Unicode & bitmap fonts (`.ttf`/`.otf`/`.woff`/`.fnt`/`.bdf`/`.json`), `PSMT8` textures (`.cbt`), SPU2 ADPCM audio (`.vag`/`.cas`), and `CVF2` video (`.cvf`) via **statically embedded FFmpeg 7.1.1 WebAssembly**, inspect MIPS R5900 + 128-bit MMI disassembly and Graphic Synthesizer `GIFtag` packets, run the interactive `citrine ui` (`Opal` TUI) inside `xterm.js`, and master bootable PlayStation 2 `.ISO` discs entirely in your browser with **zero backend servers**.

- Includes all **24 PlayStation 2 SDK examples (`01`..`24`)** with on-demand lazy media hydration and persistent IndexedDB + Origin Private File System (`OPFS`) project storage.
- Embeds a lazy-loaded, process-isolated **PlayStation 2 In-Browser Emulator (`[ PLAY ]` Tab)** powered by **[TabStationToo](https://github.com/TabStationToo/TabStationToo)** (`pcsx2-wasm`, standalone GPL-3.0 runtime) with WebGPU GS hardware rendering (2D software fallback), SPU2 Web Audio, **USB & Xbox 360 Controller auto-detection, mapping & dual-motor rumble**, live Citrine `SPRAM` heap/GC telemetry, and warm multi-boot `.ISO` / `BOOT.ELF` hot-reloading (`Ctrl+Shift+R`).
- Ships a curated **[`CC0-1.0` Public Domain Starter Asset Library](CREDITS.md)** (`assets/cc0_library/`) that automatically records creator attributions in your project's `CREDITS.txt`.
- Features an integrated **`[ DOCS ]` Viewer** covering both **Citrine SDK Guides (25) + PlayStation 2 API Reference (232 types)** and **live AST documentation for the game currently being worked on** (with 1-click jump to `file:line` in CodeMirror 6).
- Launch locally against any game project with **`citrine editor`**:
  ```bash
  # Launch Citrine Web Studio locally on http://127.0.0.1:7900 (Cross-Origin Isolated)
  citrine editor

  # Mount a local PlayStation 2 game directory directly into Web Studio & live Game Docs
  citrine editor ./my_ps2_game --port 7900
  ```

---

## Overview

**Citrine** brings idiomatic, type-safe **Crystal** to homebrew and commercial-scale 2D/3D game development on the **Sony PlayStation 2 (PS2)** — with zero external MIPS cross-compiler toolchains, zero Docker containers, and **zero raw pointer management required**.

1. **GC-First Idiomatic Crystal**: Write normal Crystal `class`es, value `struct`s, `Array(T)`, `Hash(K, V)`, `Bytes`, `Random`, and fibers. Temporary allocations rewind in $O(1)$ at V-Blank, user `struct`s automatically promote from Scratch to Heap when stored in fields or collections (with value-copy isolation and zero-allocation in-place `arr[i].field += x` mutation), and an incremental V-Blank mark-sweep GC handles long-lived object graphs without frame drops.
2. **Native MIPS R5900 Emitter & Dynamic `COV1` Overlays**: Compiles Crystal directly to PlayStation 2 ELFs (`CITRINE.ELF`), Citrine-32 bytecode (`.cbc`), and dynamically loaded native MIPS R5900 room overlays (`.ovl`) via `Citrine::OverlayScene(State)` and `Citrine.export_overlay`.
3. **Code-First Contiguous DVD Layout (`Citrine.disc_layout`)**: Pure-Crystal ISO9660 + `.PAK` builder (`Citrine::IsoBuilder`) packs global assets and per-level zones into zero-gap physical LBA sector blocks (`[COV1 .OVL -> Static Assets -> .CAS Audio Stream]`) in milliseconds without `mkisofs`.
4. **Full 2D & 3D PS2 Hardware Engine**: Immediate-mode and retained 3D meshes (`.cbm`), 8 hardware GS `ALPHA_1` 3D blend modes, hardware per-vertex GS fog, nearest/linear texture filtering, 3D billboards & particles, baked 3D collision & trigger worlds (`.ccol`), rigid sphere physics, `FPSController3D`, `SpriteSheet`, kerning-aware bitmap fonts (`.cbf`), and DualShock-navigable `UI::Nav` / `UI::FocusGrid`.
5. **Hardware SPU2 Optical Audio (`S.IRX` & `.cas`) & Bus-Aware Sound**: Asynchronous IOP double-buffered `.cas` stereo ADPCM streaming, 48-voice SPU2 `.vag` sound banks with hardware `Sound#duration` inspection, `Audio::SoundGroup` round-robin/random pools, and automatic per-overlay SPU2 voice/sample reclamation.
6. **Live PCSX2 PINE Telemetry, Virtual Pad & `cradare2` Debugging**: Sub-second compilation, headless hardware regression specs with virtual DualShock button injection, 32 MB RDRAM + 16 KB SPRAM forensic memory dumps, and source-mapped GDB/radare2 debugging.

---

## Developer Guides

- [**Memory & Garbage Collection Guide**](docs/guides/MEMORY_AND_GC.md) — GC-first Crystal model, automatic `struct` Scratch-to-Heap promotion, zero-allocation `Array(Struct)` mutation, `@[ScratchOnly]`, and live heap telemetry.
- [**Overlays & Contiguous Disc Layout Guide**](docs/guides/OVERLAYS_AND_DISC_LAYOUT.md) — Building multi-room PS2 games with `Citrine::OverlayScene(State)`, `Citrine.export_overlay`, automatic VRAM/SPU2 reclamation, and `Citrine.disc_layout`.
- [**3D Rendering, Collision & Asset Conditioning Guide**](docs/guides/3D_COLLISION_AND_ASSETS.md) — `.cbt` textures, `SpriteSheet`, `.cbf` bitmap fonts, `.cbm` 3D models, `.ccol` collision/trigger worlds, `FPSController3D`, GS blend modes, fog, and `Citrine::FS` / `BinaryReader`.
- [**Citrine-32 Bytecode & ISA Specification**](docs/BYTECODE_SPEC.md) — Register window layout, opcode encoding, and native runtime ABI.

---

## Architecture

```
+------------------------------------------------------------------------------+
|                         Idiomatic Crystal Game Code                          |
|   (Classes, Structs, Array/Hash, OverlayScene(State), 3D/2D, Audio, Fibers)  |
+------------------------------------------------------------------------------+
                                       |
                         [citrine iso main.cr --release]
                        (Crystal AST -> Citrine-32 & MIPS)
                                       |
        +------------------------------+------------------------------+
        v                              v                              v
+---------------+              +---------------+              +---------------+
|  CITRINE.ELF  |              |  ovl/rXX.ovl  |              |  R00..RNN.PAK |
| + GAME.CBC    |              | (COV1 Native  |              | (Zero-Gap LBA |
| (Boot Kernel) |              | MIPS Overlays)|              |  Sector Zones)|
+---------------+              +---------------+              +---------------+
        |                              |                              |
        +------------------------------+------------------------------+
                                       v
                         +---------------------------+
                         |   Citrine::IsoBuilder     |
                         | Pure-Crystal ISO9660/UDF  |
                         | + DISC.TOC + .map.json    |
                         +---------------------------+
                                       |
                                       v
+------------------------------------------------------------------------------+
|                        Sony PlayStation 2 Hardware                           |
|                                                                              |
|  [Emotion Engine CPU (MIPS R5900 @ 294.912 MHz, 32 MB RDRAM, 16 KB SPRAM)]   |
|    * 128-bit QWORD Values (`lq`/`sq`) & SPRAM Register Window ($k0 @ 0x7000) |
|    * Tier 1: 256 KB Per-Frame Scratch Pool (O(1) V-Blank rewind)             |
|    * Tier 2: COV1 Code Overlays & `:room` VRAM / SPU2 Watermark Arenas       |
|    * Tier 3: Incremental V-Blank Mark-Sweep GC (traces Heap, Globals, State) |
|                                                                              |
|  [Graphics Synthesizer (GS @ 147.456 MHz, 4 MB eDRAM)]                       |
|    * DMA Channel 2 GIF Packet Engine: 3D `.cbm` meshes, 8 GS blend modes,    |
|      per-vertex hardware fog, billboards, particles, CLUT4/8 `.cbt` sprites  |
|                                                                              |
|  [IOP Coprocessor & SPU2 Sound Processor (2 MB Sound RAM, 48 Voices)]        |
|    * S.IRX: Double-buffered asynchronous `.cas` optical disc audio streaming |
|    * CIO.IRX: Fast LBA sector reads for `.PAK` & `COV1` overlay loading      |
+------------------------------------------------------------------------------+
                                       ^
                                       | (PCSX2 PINE TCP 28011 / GDB RSP)
                   [Citrine::Debugger::PineClient & cradare2]
```

---

## Quickstart: Writing Games in Crystal

### 1. Single-File 2D Game (Zero Pointers, Built-In `Random`, `SpriteSheet` & `Input`)

```crystal
require "citrine"
require "citrine/system"
require "citrine/ui"

struct Star
  property x : Float32
  property y : Float32
  property speed : Float32

  def initialize(@x : Float32, @y : Float32, @speed : Float32)
  end
end

Citrine.init_window(640, 448, "Star Runner PS2")
Citrine.set_target_fps(60)

rng = Random.new(2026_u32)
stars = [] of Star
64.times do
  stars << Star.new(rng.next_float * 640.0_f32, rng.next_float * 448.0_f32, 60.0_f32 + rng.next_float * 140.0_f32)
end

pos = Vector2.new(320.0_f32, 224.0_f32)

Citrine.main_loop do
  dt = Citrine.frame_time

  # Port-agnostic DualShock 2 D-Pad + Left Analog Stick movement
  pos.x = (pos.x + Citrine::Input.move_x * 240.0_f32 * dt).clamp(24.0_f32, 616.0_f32)
  pos.y = (pos.y + Citrine::Input.move_y * 240.0_f32 * dt).clamp(24.0_f32, 424.0_f32)

  # Zero-allocation in-place mutation of `Array(Star)` elements!
  i = 0
  while i < stars.size
    stars[i].x -= stars[i].speed * dt
    if stars[i].x < 0.0_f32
      stars[i].x = 640.0_f32
    end
    i += 1
  end

  Citrine.begin_drawing
  Citrine.clear_background(Color.new(10_u8, 12_u8, 24_u8))

  stars.each do |s|
    Citrine.draw_rectangle(s.x.to_i, s.y.to_i, 2, 2, Color::White)
  end

  Citrine.draw_circle(pos.x, pos.y, 14.0_f32, Color::Yellow)
  Citrine.draw_text("Crystal on PlayStation 2 — Live Heap: #{Citrine::System.live_heap_bytes // 1024} KB", 24, 24, 16, Color::White)
  Citrine.end_drawing
end

Citrine.close_window
```

### 2. Multi-Room 3D Game (`Citrine.disc_layout` + `Citrine::OverlayScene`)

Scale to 30+ 3D levels while keeping only **one room's compiled MIPS code, 3D meshes, textures, and SPU2 SFX** in PlayStation 2 memory at a time:

```crystal
# src/shared/game_state.cr
class GameState
  property next_room : Int32 = -1
  property coins : Int32 = 0
end
```

```crystal
# src/rooms/r00_courtyard.cr
require "citrine"
require "citrine/overlay"
require "citrine/collision3d"
require "citrine/fps"
require "citrine/audio"
require "../shared/game_state"

class CourtyardRoom < Citrine::OverlayScene(GameState)
  @model : Model
  @world : Citrine::Collision3D::CollisionWorld3D
  @fps   : Citrine::FPS::FPSController3D
  @coin  : Sound

  def initialize(state : GameState)
    super(state)
    @model = Model.load("r00_courtyard/room.cbm")
    @world = Citrine::Collision3D::CollisionWorld3D.load("r00_courtyard/world.ccol")
    @fps   = Citrine::FPS::FPSController3D.new(Vector3.new(0.0_f32, 1.7_f32, 4.0_f32))
    @coin  = Citrine::Audio.load_sfx("r00_courtyard/coin.vag")
    Citrine::Audio.play_music("r00_courtyard/music.cas", loop: true)
  end

  def update(dt : Float32) : Nil
    @fps.step(@world, dt)
    if @world.trigger_entered?(1)
      @coin.play
      state.coins += 1
      state.next_room = 1
    end
  end

  def draw : Nil
    Citrine.clear_background(Color.new(135_u8, 190_u8, 235_u8))
    Citrine.begin_mode_3d(@fps.camera)
    Citrine.draw_model(@model, Vector3.zero, 1.0_f32, Color::White)
    Citrine.end_mode_3d
  end
end

Citrine.export_overlay(CourtyardRoom, GameState)
```

```crystal
# main.cr
require "citrine"
require "citrine/overlay"
require "./src/shared/game_state"

# Packs GLOBAL.PAK + R00.PAK..RNN.PAK end-to-end on DVD with [OVL -> Static -> .CAS] ordering:
Citrine.disc_layout do
  media :dvd
  contiguous_zones!

  zone :global_boot, pack: "GLOBAL.PAK" do
    place "assets/global/**"
  end

  rooms "src/rooms/r*.cr", assets_dir: "assets/rooms", pack_prefix: "R"
end

Citrine.init_window(640, 448, "My 3D PS2 Game")
state = GameState.new
Citrine::Overlay.load("ovl/r00_courtyard.ovl", state)

Citrine.main_loop do
  if state.next_room >= 0
    nxt = state.next_room
    state.next_room = -1
    # Automatically unloads previous room's code, `:room` GS VRAM, SPU2 `.vag` SFX, fibers & heap!
    Citrine::Overlay.load("ovl/r0#{nxt}.ovl", state)
  end

  Citrine::Overlay.update(Citrine.frame_time)

  Citrine.begin_drawing
  Citrine::Overlay.draw
  Citrine.end_drawing
end
```

---

## CLI Toolkit (`citrine`)

Build the `citrine` executable:

```bash
shards install
crystal build src/citrine.cr -o bin/citrine --release
```

### CLI Command Reference

| Command | Usage | Description |
| :--- | :--- | :--- |
| `citrine ui` / `tui` | `citrine ui` | Launch the interactive Opal Terminal Dashboard for projects, builds, disassembly, and tests |
| `citrine new` | `citrine new <project_name>` | Scaffold a new Citrine PS2 project with config, directories, and entry template |
| `citrine compile` | `citrine compile <file.cr> [-o out.cbc] [--release]` | Compile Crystal source into Citrine-32 Bytecode (`.cbc`) and source maps (`.cbcsym`) |
| `citrine iso` | `citrine iso <file.cr \| file.cbc> [-o game.iso] [--release] [--map]` | Compile entry + `COV1` overlays, pack `.PAK` zones, and build a bootable PS2 ISO9660 disc (with optional `.map.json` LBA report) |
| `citrine pack` | `citrine pack <dir> [-o archive.pak]` | Build or inspect 2,048-byte sector-aligned `CPA1` `.PAK` archives |
| `citrine run` | `citrine run [file.cr \| game.iso] [--watch] [--batch] [--host]` | Compile, package ISO, and launch in PCSX2 (or desktop host simulator) with live log streaming |
| `citrine import` | `citrine import <type> <file> [options]` | Transcode media for PS2 (`video` `.cvf`/`.pss`, `audio` `.vag`, `cdda` `.raw`, `album`, `texture` `.cbt`, `auto`, `probe`) |
| `citrine test` | `citrine test [spec_path \| --headless]` | Execute compiler specs and automated headless PCSX2 hardware test suites |
| `citrine profile` | `citrine profile [file \| --all-examples]` | Run radare2 ELF section audit + live PCSX2 PINE heap/VRAM/GC hardware profiler |
| `citrine mem-check` | `citrine mem-check [file] [--gdb <port>] [--timeout <s>]` | Audit memory leaks, SPRAM/stack canaries, and heap invariants under PCSX2 |
| `citrine mem-dump` | `citrine mem-dump <file> [options]` | Capture and forensically audit full 32 MB EE RDRAM + 16 KB SPRAM snapshots via PINE |
| `citrine inspect` | `citrine inspect <elf \| iso> [--gif] [--disasm]` | Validate PS2 ELF segments, GS GIF DMA packets, ISO9660 extents, and MIPS code |
| `citrine disasm` | `citrine disasm <file.cbc>` | Disassemble `.cbc` bytecode with Crystal source-line annotations |
| `citrine debug` | `citrine debug <file.cbc> [--port <port>]` | Launch interactive `radare2` session attached to PCSX2 via PINE GDB RSP proxy |
| `citrine monitor` | `citrine monitor [--port <port>]` | Live terminal telemetry monitor for EE registers, SPRAM, and GC metrics |
| `citrine version` | `citrine version` | Print Citrine SDK version |

---

## Modular Subsystems Reference

| Require Path | Key Types & APIs | Description |
| :--- | :--- | :--- |
| `require "citrine"` | `Citrine`, `VideoMode`, `Texture`, `SpriteSheet`, `Font`, `TextAlign`, `Model`, `Sound`, `Color`, `Vector2`, `Vector3`, `Matrix4`, `Random`, `Button` | Core PS2 kernel, `EDTV_480P` / `NTSC_480I` / `PAL_576I` V-Blank `GS_CSR.FINISH`-synced 2D/3D display, DualShock 2 pad, `Texture#sheet`, `Font#draw_centered` / `#draw_right`, `Random`, `Array#sample`, fibers & channels |
| `require "citrine/overlay"` | `Citrine::Overlay`, `Citrine::OverlayScene(T)`, `Citrine.export_overlay` | Typed GC-safe `COV1` native MIPS code overlays with automatic `:room` VRAM, SPU2 `.vag` SFX, fiber, and heap reclamation |
| `require "citrine/fs"` | `Citrine::FS`, `Citrine::BinaryReader` | Zero-pointer VFS readers (`read_bytes`, `read_text`, `exists?`, `size`, `open_reader`) over `.PAK` archives and `cdrom0:` |
| `require "citrine/system"` | `Citrine::System`, `Citrine::Input` | Real-time EE CPU/frame µs, GIF QWC, GC/VRAM/SPU2 memory telemetry, and port-agnostic DualShock 2 input helpers |
| `require "citrine/ui"` | `Citrine::UI`, `UI::Nav`, `UI::FocusGrid` | Immediate-mode widgets plus D-Pad/Left-Stick edge-triggered 1D & 2D menu/keypad focus controllers |
| `require "citrine/audio"` | `Citrine::Audio`, `Audio::SoundGroup`, `AudioBus`, `Sound#duration` | Bus-aware SPU2 `.vag` voices (`Master`, `Music`, `SFX`, `Voice`), round-robin/random `SoundGroup`, hardware `Sound#duration`, and `S.IRX` `.cas` optical streaming |
| `require "citrine/gl"` | `Citrine::GL`, `BlendMode3D` | Low-level GS control: 8 hardware 3D blend modes (`Opaque`, `Alpha`, `Additive`, `Subtractive`, `Multiply`, `Screen`, `FixedAlpha`, `Premultiplied`), per-vertex GS fog, depth mask, nearest-filter override |
| `require "citrine/collision3d"` | `CollisionWorld3D`, `RigidSpherePool`, `RaycastHit` | Zero-allocation `.ccol` 3D collision & FNV-1a named trigger world, swept sphere sliding, look-ray queries, and pooled 3D rigid spheres |
| `require "citrine/fps"` | `Citrine::FPS::FPSController3D` | GoldSrc-style 3D first-person controller with DualShock 2 dual-stick look/move, gravity, slopes, footsteps, and look-ray interaction focus |
| `require "citrine/billboard3d"` | `Citrine::Billboard3D`, `BillboardMode` | Camera-facing (`FullView`), Y-axis locked (`YLocked`), and fixed-yaw (`FixedWall`) 3D textured quads with alpha cutout or GS blending |
| `require "citrine/particles3d"` | `Citrine::Particles3D::ParticleEmitter3D` | Zero-heap-churn 3D billboard particle emitters (`Box`, `Sphere`, `Cone`) |
| `require "citrine/video"` | `Citrine::VideoStream` | Sector-interleaved `.cvf` and IPU `.pss` full-motion video playback |
| `require "citrine/draw2d"` | `Citrine::Draw2D`, `Transform2D` | 2D affine transform stack, CLUT palette swapping, rotated text, and styled shapes |
| `require "citrine/draw3d"` | `Citrine::Draw3D` | Perspective camera helpers, cubes, wireframes, grids, and lighting |
| `require "citrine/physics"` | `PhysicsWorld2D`, `VerletPool` | Fixed-point 2D rigid bodies, spatial hash grids, and 2D/3D Verlet cloth & constraints |
| `require "citrine/shader"` | `Citrine::Shader::Pipeline` | Programmable VU1 vertex pipelines and multi-pass GS raster effects |
| `require "citrine/compute"` | `Citrine::Compute` | VU0 SIMD micro-mode mathematical kernels |
| `require "citrine/inputmap"` | `Citrine::InputMap` | Godot-style semantic action bindings, combos, and analog deadzone curves |

---

## Examples & Showcases

### Core Examples (`examples/`)

| Example | Path | Highlights |
| :--- | :--- | :--- |
| **01 Hello World** | [`examples/01_hello_world`](examples/01_hello_world/main.cr) | 60 FPS main loop, GS 2D primitives, and typography |
| **02 Shapes & Text** | [`examples/02_shapes_and_text`](examples/02_shapes_and_text/main.cr) | Subpixel circles, rectangles, color palettes, and profiler HUD |
| **03 Entity Fibers** | [`examples/03_entity_fibers`](examples/03_entity_fibers/main.cr) | Cooperative entity AI coroutines on the Emotion Engine |
| **04 Safety & Panic** | [`examples/04_safety_and_panic`](examples/04_safety_and_panic/main.cr) | SPRAM stack canaries (`0xDEADBEEF`) and PS2 diagnostic crash screen |
| **05 InputMap & RNG** | [`examples/05_hello_world`](examples/05_hello_world/main.cr) | Semantic `InputMap` bindings and pseudo-random motion |
| **06 DVD Bounce** | [`examples/06_dvd_bounce`](examples/06_dvd_bounce/main.cr) | Multi-sprite GS primitive throughput stress test |
| **07 Primitives 2D/3D** | [`examples/07_primitives_2d_3d`](examples/07_primitives_2d_3d/main.cr) | Combined 2D HUD and 3D perspective rendering |
| **08 Controller Tester** | [`examples/08_controller_tester`](examples/08_controller_tester/main.cr) | Full DualShock 2 analog sticks, pressure buttons, and vibration motors |
| **09 Concurrency** | [`examples/09_concurrency_showcase`](examples/09_concurrency_showcase/main.cr) | CSP `Channel(T)`, `WaitGroup`, and fiber scheduling |
| **10 CD Player** | [`examples/10_cd_player`](examples/10_cd_player/main.cr) | Optical SPU2 `.cas` / CD-DA audio streaming via `S.IRX` |
| **11 Macro ECS** | [`examples/11_macro_ecs_showcase`](examples/11_macro_ecs_showcase/main.cr) | Compile-time Crystal macro Entity Component System |
| **12 Immediate UI** | [`examples/12_immediate_ui`](examples/12_immediate_ui/main.cr) | DualShock-navigable panels, sliders, checkboxes, and progress bars |
| **13 Physics & Particles** | [`examples/13_physics_and_particles`](examples/13_physics_and_particles/main.cr) | Particle emitters and 2D kinematics |
| **14 Creative Coding** | [`examples/14_creative_coding`](examples/14_creative_coding/main.cr) | Generative geometry and trigonometry |
| **15 Rigid Body Physics** | [`examples/15_rigid_body_physics`](examples/15_rigid_body_physics/main.cr) | 3D rigid body collisions and impulse response |
| **16 Shaders & Post-FX** | [`examples/16_shaders_and_postfx`](examples/16_shaders_and_postfx/main.cr) | GS blend passes and post-processing |
| **17 Inline Assembly** | [`examples/17_inline_assembly`](examples/17_inline_assembly/main.cr) | Inline MIPS R5900 `asm`, COP0 cycle counters, and VU0 SIMD |

### Advanced Demos & `COV1` Overlay Showcase (`adv_examples/`)

| Demo | Path | Highlights |
| :--- | :--- | :--- |
| **00 Overlay Demo Menu** | [`adv_examples/00_adv_example_menu`](adv_examples/00_adv_example_menu/main.cr) | Compiles all 11 advanced 3D demos as `COV1` overlays on one disc with 3-minute attract-mode shuffle and zero-leak hot-swapping |
| **01 Verlet Windmill** | [`adv_examples/01_verlet_windmill_chamber`](adv_examples/01_verlet_windmill_chamber/main.cr) | Real-time Verlet physics chamber |
| **02 3D Cloth & Spheres** | [`adv_examples/02_3d_verlet_cloth_and_spheres`](adv_examples/02_3d_verlet_cloth_and_spheres/main.cr) | Interactive 3D cloth draping over moving spheres |
| **03 VU0 Particle Nova** | [`adv_examples/03_vu0_particle_nova`](adv_examples/03_vu0_particle_nova/main.cr) | High-density VU0-accelerated 3D particle simulation |
| **04 Win95 3D Pipes** | [`adv_examples/04_win95_3d_pipes`](adv_examples/04_win95_3d_pipes/main.cr) | Classic Windows 95 3D Pipes screensaver with connected pipe/joint coloring |
| **05 Win95 3D Maze** | [`adv_examples/05_win95_3d_maze`](adv_examples/05_win95_3d_maze/main.cr) | Classic Windows 95 3D Maze screensaver with textured walls and solver |
| **06 PS2 Starfield Odyssey** | [`adv_examples/06_ps2_starfield_odyssey`](adv_examples/06_ps2_starfield_odyssey/main.cr) | High-speed 3D starfield with planets, nebulae, and flybys |
| **07 Win95 Mystify** | [`adv_examples/07_win95_mystify`](adv_examples/07_win95_mystify/main.cr) | Multi-trail bouncing polygon ribbons with GS additive blending |
| **08 Win95 3D FlowerBox** | [`adv_examples/08_win95_3d_flowerbox`](adv_examples/08_win95_3d_flowerbox/main.cr) | Morphing 3D subdivided cube-to-flower mesh deformation |
| **09 GL 3D Blend Alchemy** | [`adv_examples/09_gl_3d_blend_alchemy`](adv_examples/09_gl_3d_blend_alchemy/main.cr) | All 8 hardware GS `ALPHA_1` 3D blend modes side-by-side in 3D space |
| **10 GL Color Space Volume** | [`adv_examples/10_gl_3d_color_space_volume`](adv_examples/10_gl_3d_color_space_volume/main.cr) | Translucent volumetric 3D RGB/HSV color lattice |
| **11 GL Crystal Cathedral** | [`adv_examples/11_gl_3d_crystal_cathedral`](adv_examples/11_gl_3d_crystal_cathedral/main.cr) | Stained-glass light shafts, multiplicative shadows, and additive stained reflections |

### Full-Game Reference Port: `solo_oasis_ps2`
- **32-Room 3D First-Person Exploration Game** (*Solo Oasis : Unlimited Places*, ported from Godot 4.7 to PlayStation 2) written in **100% GC-managed Crystal with zero raw pointers** (`0` `Pointer` / `malloc` / `GC.free` calls across `main.cr` and all 32 `COV1` room overlays), featuring contiguous per-room DVD `.PAK` blocks (`R00.PAK` .. `R31.PAK`), diegetic loading screens, 3D collision & interactive props, and a 22m 47s sample-accurate `.cas` + `.cseq` press conference timeline.

---

## Testing & Hardware Verification

```bash
# Run compiler, type-safety, bytecode, and DX ergonomics specs
crystal spec

# Run live headless PCSX2 hardware & PINE memory-safety specs
crystal spec spec/ps2/
```

In headless PCSX2 specs, `Citrine::Debugger::PineClient` can inspect all VM/GC/canary telemetry and inject virtual DualShock 2 Port 0 button presses (`pine.tap_button`, `pine.hold_buttons`, `pine.release_buttons`) through `SPRAM_VIRTUAL_PAD` (`0x7000004C`).

---

## License

This project is licensed under the MIT License — see the [LICENSE](LICENSE) file for details.
