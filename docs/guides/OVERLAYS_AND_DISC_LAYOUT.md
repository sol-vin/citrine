# Overlays & Contiguous Disc Layout Guide (`COV1` & `Citrine.disc_layout`)

Large PlayStation 2 games with dozens of levels cannot keep every room's compiled MIPS machine code, 3D meshes, textures, and audio resident in 32 MB of EE RAM, 4 MB of GS VRAM, and 2 MB of SPU2 RAM at the same time.

Citrine solves both **memory residency** and **DVD optical seek latency** with two paired code-first systems:
1. **`Citrine::OverlayScene(State)` & `Citrine.export_overlay`** (`COV1` dynamically loaded native MIPS R5900 code overlays).
2. **`Citrine.disc_layout`** (physical LBA zero-gap `.PAK` archive layout).

---

## 1. Defining Shared Game State & Room Overlays

Instead of passing raw memory addresses between your boot kernel and room overlays, define a normal Crystal class for persistent state:

```crystal
# src/shared/game_state.cr
class GameState
  property current_room : Int32 = 0
  property next_room : Int32 = -1
  property coins : Int32 = 0
  property master_volume : Int32 = 100
end
```

Each room inherits from `Citrine::OverlayScene(GameState)` (or a project base class `RoomBase < Citrine::OverlayScene(GameState)`) and exports itself with a single line:

```crystal
# src/rooms/r00_hub.cr
require "citrine"
require "citrine/overlay"
require "../shared/game_state"

class HubRoom < Citrine::OverlayScene(GameState)
  @room_mesh : Model
  @chime : Sound

  def initialize(state : GameState)
    super(state)
    # Assets loaded during an overlay automatically belong to the `:room` arena!
    @room_mesh = Model.load("r00/room.cbm")
    @chime = Citrine::Audio.load_sfx("r00/chime.vag")
  end

  def update(dt : Float32) : Nil
    if Citrine::Input.pressed?(Button::Cross)
      @chime.play
      state.coins += 1
    end
  end

  def draw : Nil
    @room_mesh.draw(Vector3.zero)
  end
end

Citrine.export_overlay(HubRoom, GameState)
```

---

## 2. Hosting Overlays in `main.cr`

In `main.cr`, load, step, and unload the active room overlay through `Citrine::Overlay`:

```crystal
require "citrine"
require "citrine/overlay"
require "./src/shared/game_state"

state = GameState.new
Citrine::Overlay.load("ovl/r00_hub.ovl", state)

Citrine.main_loop do
  dt = Citrine.frame_time

  if state.next_room >= 0
    target = state.next_room
    state.next_room = -1
    # Unloads active overlay & reclaims 100% of room VRAM, SPU2 SFX, fibers, and heap!
    Citrine::Overlay.load("ovl/r0#{target}.ovl", state)
  end

  Citrine::Overlay.update(dt)

  Citrine.begin_drawing
  Citrine.clear_background(Color::Black)
  Citrine::Overlay.draw
  Citrine.end_drawing
end
```

### What `Citrine::Overlay.unload` Automatically Reclaims
When an overlay unloads (or when `Citrine::Overlay.load` transitions to the next overlay):
1. Calls `scene.unload` on your `OverlayScene` instance.
2. Closes any active room `.cas` SPU2 background stream.
3. Stops all SPU2 voices and frees every `.vag` sound handle (`0x4001..0x4040`) loaded while the overlay was resident (`pre_sfx_mask` hardware watermark).
4. Cancels any cooperative fibers spawned inside the overlay PC range (`0x002B8000..0x002F8000`).
5. Resets the `:room` GS VRAM texture arena (`Citrine.unload_room_textures`) back to the boot kernel's `:global` watermark in $O(1)$.
6. Clears the overlay scene root and triggers a full mark-sweep GC pass so 0 bytes leak across room transitions.

---

## 3. Declarative Contiguous DVD Layout (`Citrine.disc_layout`)

Place `Citrine.disc_layout` in `main.cr` to pack your global boot assets and every room into **zero-gap physical LBA `.PAK` zones** on the ISO9660 disc:

```crystal
Citrine.disc_layout do
  media :dvd
  contiguous_zones!

  # Loaded once at boot into `:global` VRAM / SPU2 RAM
  zone :global_boot, pack: "GLOBAL.PAK" do
    dir "assets/global", prefix: "global"
  end

  # Automatically discovers src/rooms/r00*.cr .. src/rooms/r31*.cr,
  # compiles each to ovl/<stem>.ovl, pairs assets/rooms/<stem>_*/,
  # and packs R00.PAK .. R31.PAK in [OVL -> Static Assets -> .CAS Stream] sector order!
  rooms "src/rooms/r*.cr", assets_dir: "assets/rooms", pack_prefix: "R"
end
```

Inside every room `.PAK`, `Citrine::IsoBuilder` automatically sorts sectors in optimal optical head order:
1. **`COV1` Overlay (`ovl/rXX.ovl`)** — first sectors read upon room entry.
2. **Static Assets (`.cbm`, `.ccol`, `.cbt`, `.cbf`, `.vag`, `.cseq`)** — sequential burst load during the loading screen.
3. **Streamed Media (`.cas`, `.cvf`)** — outer sectors of the room block so `S.IRX` streams audio sequentially with zero seek thrashing.

Build the ISO and emit a JSON physical sector map with:

```bash
citrine iso main.cr -o game.iso --release --map
```
