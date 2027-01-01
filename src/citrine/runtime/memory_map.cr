require "../ast/types"

module Citrine
  module Runtime
    # Single source of truth for the PlayStation 2 Emotion Engine (R5900) 32 MB RDRAM
    # and 16 KB Scratchpad RAM (SPRAM) virtual memory layout.
    module MemoryMap
      # --- Main RDRAM Regions (32 MB: 0x00100000 - 0x01FFFFFF) ---
      TEXT_BASE                 = 0x00100000_u32 # .text native MIPS R5900 code (max 1.5 MB)
      TEXT_MAX_BYTES            = 0x00180000_u32
      MIN_VALID_READ_PTR        = 0x00100000_u32
      MIN_WRITABLE_PTR          = 0x00280000_u32
      CLASS_PROP_BASE           = 0x002A0000_u32 # .bss static class/module/global vars (48 KB, GC-scanned)
      CLASS_PROP_LIMIT          = 0x002AC000_u32
      EXC_SAVED_REGS_BASE       = 0x002AC000_u32 # 16 x 24B saved $s2..$s7 for exception unwind frames (GC-scanned)
      EXC_SAVED_REGS_LIMIT      = 0x002AC200_u32
      C_CALLBACK_PROCS_BASE     = 0x002AC200_u32 # 64 sigs x 16 slots x 4B GC-scanned C callback Proc roots (4 KB)
      C_CALLBACK_PROCS_LIMIT    = 0x002AD200_u32
      C_CALLBACK_CURSOR_BASE    = 0x002AD200_u32 # 64 x 4B per-signature round-robin slot cursors (non-GC)
      C_RUNTIME_ERRNO_ADDR      = 0x002AD400_u32 # 4B static C errno storage
      C_RUNTIME_DSO_ADDR        = 0x002AD404_u32 # 4B static C++ __dso_handle storage
      C_RUNTIME_RAND_SEED_ADDR  = 0x002AD408_u32 # 4B static C rand()/srand() PRNG state
      C_RUNTIME_FMT_BUF_ADDR    = 0x002AD410_u32 # 1024B static printf scratch buffer
      C_RUNTIME_STDIO_BASE_ADDR = 0x002AD820_u32 # 3 x 16B sentinel FILE descriptors (stdin/stdout/stderr)
      PERIPH_BSS_BASE           = 0x002B0000_u32 # Peripheral, FAT32, MC, CDVD & USB .bss workspace (32 KB)
      SMAP_RX_BSS_BASE          = 0x002B8000_u32 # SMAP Ethernet RX/TX socket buffers (16 KB)
      GS_TEX_BSS_BASE           = 0x002BC000_u32 # GS VRAM texture descriptors & 7,424-bit block bitmap (3 KB)
      SPU_SFX_BSS_BASE          = 0x002BCC00_u32 # 64 x 16B SPU2 SFX descriptors (1 KB)
      GS_TEX_UPLOAD_BSS_BASE    = 0x002BD000_u32 # 16B-aligned GIF IMAGE upload staging (2.25 KB)
      GL_STATE_BSS_BASE         = 0x002BE000_u32 # 3D/2D Citrine::GL 4x4 matrix stack, GS blend/depth state & clip scratch (4 KB)
      SOUND_SIF_DMA_ADDR        = 0x002BFE80_u32 # Static 16B-aligned SifCmdHeader_t + SifDmaTransfer_t (32 B)
      PANIC_BUF_ADDR            = 0x002BFF00_u32 # OOM-safe crash message buffer (256 B)
      BSS_LIMIT                 = 0x002C0000_u32 # Upper bound of 128 KB .bss cleared at _start
      BSS_CLEAR_BYTES           = 0x00020000_u32 # 128 KB cleared at _start (0x002A0000..0x002BFFFF)
      SPLASH_VADDR              = 0x002C0000_u32 # Boot splash GIF packet (repurposed post-boot as Dynamic Overlay Slot)
      OVERLAY_META_ADDR         = 0x002C0000_u32 # 64B COV1 active dynamic code overlay runtime control block
      OVERLAY_TEXT_BASE         = 0x002C0040_u32 # ~1,024 KB executable MIPS R5900 overlay code slot (1 active at a time)
      OVERLAY_TEXT_LIMIT        = 0x003C0000_u32
      OVERLAY_TEXT_MAX_BYTES    = 0x000FFFC0_u32
      OVERLAY_BSS_BASE          = 0x003C0000_u32 # ~128 KB overlay-isolated static/class properties (zeroed on offload)
      OVERLAY_BSS_SAFE_LIMIT    = 0x003DFFF0_u32
      OVERLAY_CANARY_ADDR       = 0x003DFFF0_u32 # Boundary canary guarding .ovl_bss -> MARK_STACK_BASE (0x003E0000)
      MARK_STACK_BASE           = 0x003E0000_u32 # 128 KB iterative GC mark worklist & finalizer queue
      MARK_STACK_LIMIT          = 0x00400000_u32
      SCRATCH_BASE              = 0x00400000_u32 # Tier 1 per-frame scratch pool (512 KB)
      SCRATCH_SAFE_LIMIT        = 0x0047FFF0_u32 # Usable scratch ceiling (top 16B quadword reserved for guard canary)
      SCRATCH_CANARY_ADDR       = 0x0047FFF0_u32 # 5th Hardware Canary guarding Scratch -> .pad boundary
      SCRATCH_LIMIT             = 0x00480000_u32
      PAD_RUNTIME_VADDR         = 0x00480000_u32 # .pad IOP/DualShock 2/Sound bridge payload
      PAD_RUNTIME_LIMIT         = 0x00486000_u32
      PAD_RUNTIME_GP            = 0x0048B950_u32 # Relocated .pad _gp (0x00490000 - 0x46B0)
      PAD_DMA_BUF_BASE          = 0x004F0000_u32 # 2 x 256B DualShock 2 padPortOpen DMA buffers (Port 0 & 1)
      PAD_DMA_BUF_LIMIT         = 0x004F0200_u32
      RODATA_BASE               = 0x00500000_u32 # .rodata + .data (max 3 MB; must stay < 0x00800000)
      OVERLAY_RODATA_BASE       = 0x00780000_u32 # Top 512 KB of .rodata reserved for active overlay constants/strings
      OVERLAY_RODATA_LIMIT      = 0x00800000_u32
      OVERLAY_RODATA_MAX        = 0x00080000_u32
      RODATA_LIMIT              = 0x00800000_u32
      RODATA_MAX_BYTES          = 0x00300000_u32
      GIF_DMA_PHYS_BASE         = 0x00800000_u32 # 2 MB GS GIF DMA packet staging buffer (physical)
      GIF_DMA_PHYS_LIMIT        = 0x00A00000_u32
      GIF_DMA_UNCACHED_ACCEL    = 0x30800000_u32 # KUSEG Uncached Accelerated write-combining alias
      GIF_DMA_UNCACHED_SAFE     = 0x309F0000_u32 # Auto-flush threshold (leaves 64 KB margin before 0x30A00000)
      HEAP_BASE                 = 0x00A00000_u32 # Unified 18 MB managed GC heap & context arenas
      HEAP_LIMIT                = 0x01C00000_u32
      REG_OVERFLOW_BASE         = 0x01C00000_u32 # Overflow virtual register stack (1 MB)
      REG_OVERFLOW_LIMIT        = 0x01D00000_u32
      FIBER_SLOTS_BASE          = 0x01D00000_u32 # 64 x 32 KB Fiber slots (16 KB vregs + 16 KB MIPS stack)
      FIBER_SLOTS_LIMIT         = 0x01F00000_u32
      MAIN_STACK_BOTTOM         = 0x01F00000_u32 # Main EE MIPS stack bottom canary address (1 MB stack)
      MAIN_STACK_TOP            = 0x01FFFFF0_u32
      RDRAM_LIMIT               = 0x02000000_u32

      # --- 16 KB Scratchpad RAM (0x70000000 - 0x70003FFF) ---
      SPRAM_BASE           = 0x70000000_u32
      SPRAM_SIZE           = 0x00004000_u32
      SPRAM_UPPER16        =         0x7000
      PRIMARY_CANARY_MAGIC = 0xDEADBEEF_u32
      MID_CANARY_MAGIC     = 0xCAFEBABE_u32
      END_CANARY_MAGIC     = 0xDEADC0DE_u32
      STACK_CANARY_MAGIC   = 0xBEEFCAFE_u32
      SCRATCH_CANARY_MAGIC = 0xC1725C2A_u32
      OVERLAY_HDR_MAGIC    = 0x434F5631_u32 # "COV1"
      OVERLAY_HDR_CANARY   = 0xC1720F1A_u32
      OVERLAY_CANARY_MAGIC = 0xC1720F1B_u32
      OVERLAY_FN_TAG_BIT   =     0x8000_u32
      OVERLAY_BREAK_TRAP   = 0x0000000D_u32 # MIPS BREAK instruction used to poison offloaded code slots
      DEAD_PAYLOAD_POISON  = 0xDEADDEAD_u32
      GC_VBLANK_THRESHOLD  = 0x00010000_u32 # 64 KB opportunistic V-Blank idle GC trigger

      # Sentinel representing `nil` for `Int32?` nilable integers so index `0` is truthy / non-nil
      NIL_INT32_SENTINEL = 0x80000000_u32

      SPRAM_PRIMARY_CANARY    = 0x0000 # 0xDEADBEEF
      SPRAM_FRAME_COUNTER     = 0x0004 # Monotonic V-Blank frame counter
      SPRAM_PAD_BUTTONS       = 0x0010 # Port 0 active button bitmask
      SPRAM_PAD_PREV          = 0x0014
      SPRAM_PAD_PRESSED       = 0x0018
      SPRAM_PAD_RELEASED      = 0x001C
      SPRAM_ANALOG_NEUTRAL    = 0x0020 # Port 0 packed sticks (0x80808080 neutral)
      SPRAM_PAD2_BUTTONS      = 0x0024 # Port 1 active button bitmask
      SPRAM_PAD2_ANALOG       = 0x0034 # Port 1 packed sticks (0x80808080 neutral; 0x0020 + 20)
      SPRAM_VIRTUAL_PAD       = 0x004C # PINE virtual pad mailbox (lo16 = held Port 0 mask, hi16 = 1-frame tap mask)
      SPRAM_RUMBLE_P0         = 0x0050 # Port 0 DualShock 2 actuator state
      SPRAM_RUMBLE_P1         = 0x0054 # Port 1 DualShock 2 actuator state
      SPRAM_GC_DISABLED       = 0x0058 # 0 = GC enabled, 1 = GC disabled
      SPRAM_GC_THRESHOLD      = 0x005C # Auto-GC live-byte watermark (starts at 512 KB)
      SPRAM_GC_ALLOC_SINCE    = 0x0060 # Bytes allocated since last GC cycle
      SPRAM_GC_TOTAL_BYTES    = 0x0064 # Cumulative heap bytes allocated
      SPRAM_GC_IN_PROGRESS    = 0x0068 # Re-entrancy guard (0 or 1)
      SPRAM_ACTIVE_REG_END    = 0x006C # Upper bound of active SPRAM virtual register window
      SPRAM_EXC_DEPTH         = 0x0070 # Active exception handler nesting depth (0..16)
      SPRAM_CURRENT_EXC       = 0x0074 # Active raised Exception pointer (GC-scanned)
      SPRAM_CURRENT_FIBER     = 0x0084 # -1 on main thread, 0..63 inside cooperative fiber
      SPRAM_FIBER_COUNT       = 0x0088 # High-water allocated fiber slot count (0..64)
      SPRAM_HEAP_TOP          = 0x008C # Current heap bump cursor (0x00A00000..0x01C00000)
      SPRAM_GIF_CURSOR        = 0x0090 # Active GS GIF packet write cursor (0x30800010..)
      SPRAM_GIF_QWC           = 0x0094 # Active GS GIF packet quadword count
      SPRAM_SCRATCH_PTR       = 0x00A0 # Tier-1 Scratch bump cursor (0x00400000..0x00480000)
      SPRAM_OVERFLOW_PTR      = 0x00A4 # RDRAM Overflow virtual register stack cursor (0x01C00000..)
      SPRAM_CONTEXT_DEPTH     = 0x00A8 # Active VM context arena nesting depth (0..8)
      SPRAM_FREE_LIST_HEAD    = 0x00B0 # Managed heap coalesced free-list head payload ptr
      SPRAM_FREE_BYTES        = 0x00B4 # Total payload bytes currently in free-list
      SPRAM_GC_CYCLES         = 0x00B8 # Total completed Citrine_GCCycle invocations
      SPRAM_EXPLICIT_ALLOCS   = 0x00BC # Live unfreed explicit user Pointer.malloc count
      SPRAM_CONTEXT_STACK     = 0x00C0 # 8 x 4B context arena heap watermarks (0x00C0..0x00DC)
      SPRAM_ENTROPY_POOL      = 0x00E0 # Hardware timing & input entropy accumulator
      SPRAM_RNG_SEED          = 0x00E4 # PRNG state word (isolated from Port 1 analog at 0x0034!)
      SPRAM_POST_INIT_MARK    = 0x00F4 # Scratch watermark frozen after first EndDrawing
      SPRAM_STRBUF_BASE       = 0x00F8 # Active single-pass scratch StringBuilder start ptr
      SPRAM_STRBUF_LEN        = 0x00FC # Active single-pass scratch StringBuilder byte length
      SPRAM_PREV_VSYNC_CYCLES = 0x0140 # EE COP0 Count ($9) sampled immediately after previous VSync
      SPRAM_LAST_WORK_US      = 0x0144 # Active EE CPU + 3D + GIF DMA + GC frame work time in microseconds
      SPRAM_LAST_FRAME_US     = 0x0148 # Total VSync-to-VSync frame duration in microseconds
      SPRAM_LAST_GIF_QWC      = 0x014C # Total GS GIF quadwords DMA'd during the previous frame
      SPRAM_TARGET_VBLANKS    = 0x0150 # V-Blank cadence divider (1 = 60 FPS, 2 = 30 FPS, 3 = 20 FPS)
      SPRAM_VIDEO_MODE        = 0x0154 # Active GS CRT mode (0 = EDTV 480p, 1 = NTSC 480i, 2 = PAL 576i)
      SPRAM_WORK_PRE_CYCLES   = 0x0158 # Pre-VSync EE COP0 cycle snapshot for work_us accumulation
      SPRAM_VP_ACTIVE         = 0x0160 # 0 = full-screen default (0,0,640,448), 1 = active sub-viewport & GS scissor
      SPRAM_VP_X              = 0x0164 # Active viewport left pixel X (0..639)
      SPRAM_VP_Y              = 0x0168 # Active viewport top pixel Y (0..511)
      SPRAM_VP_W              = 0x016C # Active viewport pixel width (1..640)
      SPRAM_VP_H              = 0x0170 # Active viewport pixel height (1..512)
      SPRAM_VP_CX             = 0x0174 # Active 3D projection center X (default 320)
      SPRAM_VP_CY             = 0x0178 # Active 3D projection center Y (default 224)
      SPRAM_VP_FOCAL_SCALE    = 0x017C # IEEE-754 Float32 viewport focal scale (default 1.0f = 0x3F800000)
      SPRAM_PAD3_BUTTONS      = 0x0180 # Port 2 active button bitmask (+4 prev, +8 pressed, +12 released)
      SPRAM_PAD3_ANALOG       = 0x0190 # Port 2 packed sticks (0x80808080 neutral)
      SPRAM_PAD4_BUTTONS      = 0x0194 # Port 3 active button bitmask (+4 prev, +8 pressed, +12 released)
      SPRAM_PAD4_ANALOG       = 0x01A4 # Port 3 packed sticks (0x80808080 neutral)
      SPRAM_RUMBLE_P2         = 0x01A8 # Port 2 DualShock 2 actuator state
      SPRAM_RUMBLE_P3         = 0x01AC # Port 3 DualShock 2 actuator state
      SPRAM_C_SAVED_FP        = 0x01B0 # Saved Citrine $fp across MIPS O32 C calls for reverse callbacks
      SPRAM_MAIN_SAVED_CTX    = 0x03C0 # Saved main scheduler context (RA, SP, S0..S7, FP: 0x03C0..0x03FF)

      SPRAM_REG_WINDOW_BASE  = 0x0400
      SPRAM_REG_WINDOW_LIMIT = 0x2F00
      SPRAM_MAX_VREGS        = (SPRAM_REG_WINDOW_LIMIT - SPRAM_REG_WINDOW_BASE) // 4
      SPRAM_MID_CANARY       = 0x3000 # 0xCAFEBABE
      SPRAM_FIBER_TABLE      = 0x3400 # 64 x 32-byte Fiber Control Blocks (0x3400..0x3BFF)
      SPRAM_EXC_UNWIND_STACK = 0x3C00 # 16 x 32-byte Exception Unwind Frames (0x3C00..0x3DFF)
      SPRAM_END_CANARY       = 0x3FFC # 0xDEADC0DE

      MAX_FIBERS        = 64
      MAX_EXC_FRAMES    = 16
      MAX_CONTEXT_DEPTH =  8
    end

    # Single source of truth for the 16-byte GC chunk header layout (`ptr - 16 .. ptr - 1`):
    #   -16(ptr): magic_state (`MAGIC_ALIVE`, `MAGIC_MARKED`, `MAGIC_FREED`)
    #   -12(ptr): payload_bytes (16B-aligned payload byte size, excluding the 16B header)
    #    -8(ptr): flags_and_tag (`FLAG_NO_SCAN | FLAG_HAS_FINALIZER | FLAG_IS_STRUCT | type_id`; or `next_free` when FREED)
    #    -4(ptr): aux_len_or_fields (byte length for String, field count for Object/Struct)
    module ObjectLayout
      HEADER_BYTES      =  16
      OFF_MAGIC         = -16
      OFF_PAYLOAD_BYTES = -12
      OFF_TOTAL_BYTES   = -12 # Backwards-compatible alias for OFF_PAYLOAD_BYTES
      OFF_FLAGS_TAG     =  -8
      OFF_AUX           =  -4

      MAGIC_ALIVE       = 0xC172A11E_u32
      MAGIC_MARKED      = 0xC172A11F_u32
      MAGIC_FREED       = 0xC172DEAD_u32
      MAGIC_ALIGNED_FWD = 0xC172F00D_u32 # 16B forwarding header for >16B aligned_alloc() chunks

      FLAG_NO_SCAN         = 0x80000000_u32
      FLAG_HAS_FINALIZER   = 0x40000000_u32
      FLAG_IS_STRUCT       = 0x20000000_u32
      FLAG_EXPLICIT_MALLOC = 0x10000000_u32
      FLAG_C_PINNED        = 0x08000000_u32
      TAG_TUPLE            =     0xF027_u32
      TAG_BIT_ARRAY        =     0xF028_u32
      TAG_NAMED_TUPLE      =     0xF029_u32
    end
  end
end
