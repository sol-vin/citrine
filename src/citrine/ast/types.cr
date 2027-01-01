module Citrine
  # Primitive value type tags used by the Citrine compiler and runtime type-checker.
  #
  # ```
  # type_tag = Citrine::ValueType::Int32
  # puts type_tag.value # => 2
  # ```
  enum ValueType : UInt8
    # Null or uninitialized pointer representation.
    Nil = 0
    # Boolean true/false flag.
    Bool = 1
    # 32-bit signed two's complement integer.
    Int32 = 2
    # 32-bit IEEE 754 single-precision floating-point number.
    Float32 = 3
    # 2D floating-point vector `(x, y)`.
    Vec2 = 4
    # 32-bit packed RGBA color word.
    Color = 5
    # Opaque hardware resource handle (texture ID, sound ID, channel ID).
    Handle = 6
    # Pointer to null-terminated ASCII string.
    String = 7
    # Pointer to allocated class or struct instance on heap or arena.
    Object = 8
  end

  # Native hardware and runtime service dispatch identifiers.
  #
  # Dispatched via `Opcode::CallNative` (0x34) with arguments starting at `R[arg_base]`.
  #
  # ## Subsystem Categories
  # - **Display & Timing** (1 - 6, 65): Window setup, FPS limiter, V-Blank wait, sleep.
  # - **2D Rasterization** (10 - 24, 100): Clear, rectangles, circles, lines, triangles, text.
  # - **3D Graphics** (25 - 29, 34): 3D camera mode, cubes, wireframes, coordinate grid, meshes.
  # - **Textures & Media** (30 - 33, 90 - 95): Texture loading, blitting, Fluorite video streaming.
  # - **Audio** (35 - 37): SPU2 sample loading, voice playback, voice stopping.
  # - **DualShock 2 Input** (40 - 44): Button state, press/release edges, analog axes, dual vibration motors.
  # - **Fibers & Channels** (66 - 67, 80 - 85): Cooperative CSP concurrency, channels, capacity, non-blocking receive.
  # - **Citrine GL** (101 - 111): Immediate-mode OpenGL 1.1 API, matrix stack, vertex coloring.
  # - **Collections** (120 - 133): Dynamic arrays, static inline arrays.
  # - **Memory IO** (140 - 148): Byte buffers, formatted output, string conversion.
  # - **Object & Pointer Model** (150 - 168): Instance allocation, field access, 8-byte aligned malloc, free-list recycling.
  # - **Type Reflection** (170 - 171): `is_a?` type checks, `as` casting.
  # - **Memory Tiers & GC** (180 - 185): Context arenas (`make_vm_context`), stats, idle VSync mark-sweep.
  # - **String Subsystem** (186 - 196): Substring search, casing, stripping, concatenation, regex matching.
  #
  # ## Example Usage
  # ```
  # # Triggering BeginDrawing via native call ID
  # Citrine::NativeId::BeginDrawing.value # => 10
  #
  # # Checking Button cross state
  # Citrine::NativeId::ButtonDown.value # => 40
  # ```
  enum NativeId : UInt16
    None                     =   0
    InitWindow               =   1
    CloseWindow              =   2
    WindowOpen               =   3
    SetTargetFPS             =   4
    GetFPS                   =   5
    GetDeltaTime             =   6
    GLStateControl           =   7
    SetVideoMode             =   8
    GetVideoMode             =   9
    BeginDrawing             =  10
    EndDrawing               =  11
    ClearBackground          =  12
    SetBlendMode             =  13
    ClearDepthBuffer         =  14
    GSDrawBatch3D            =  15
    GSDrawTexBatch3D         =  16
    OverlayLoad              =  17
    OverlayUnload            =  18
    OverlayCall              =  19
    DrawRectangle            =  20
    DrawCircle               =  21
    DrawLine                 =  22
    DrawTriangle             =  23
    DrawText                 =  24
    BeginMode3D              =  25
    EndMode3D                =  26
    DrawCube                 =  27
    DrawCubeWires            =  28
    DrawGrid                 =  29
    LoadTexture              =  30
    DrawTexture              =  31
    DrawTextureRec           =  32
    UnloadTexture            =  33
    DrawMesh                 =  34
    ButtonDown               =  40
    ButtonPressed            =  41
    ButtonReleased           =  42
    GetAnalog                =  43
    SetRumble                =  44
    ActionPressed            =  45
    ActionDown               =  46
    ActionReleased           =  47
    ActionRegister           =  48
    LoadSound                =  35
    PlaySound                =  36
    StopSound                =  37
    LoadModel                =  38
    DrawModel                =  39
    DrawModelEx              =  49
    UnloadModel              =  50
    DrawTriangle3D           =  51
    DrawBillboard            =  52
    FsReadChunk              =  53
    CdvdReadSectors          =  54
    VfsControl               =  55
    UploadTextureRaw         =  56
    UpdateTextureRaw         =  57
    TextureQuery             =  58
    EyeToyCapture            =  59
    SetDebugOverlay          =  60
    StrBufBegin              =  61
    StrBufAppendStr          =  62
    StrBufAppendVal          =  63
    StrBufFinishHeap         =  64
    Sleep                    =  65
    FiberId                  =  66
    FiberAlive               =  67
    StrBufFinishScratch      =  68
    CAbiDispatch             =  69
    Log                      =  70
    DebugLog                 =  71
    FsReadFile               =  72
    FsWriteFile              =  73
    FsExists                 =  74
    FsSize                   =  75
    FsDelete                 =  76
    FsMkdir                  =  77
    FsListDir                =  78
    PeripheralProbe          =  79
    ChannelNew               =  80
    ChannelSend              =  81
    ChannelReceive           =  82
    ChannelTryReceive        =  83
    ChannelCount             =  84
    ChannelCapacity          =  85
    UserPointerMallocBytes   =  86
    UserPointerMallocAtomic  =  87
    ShadeMeshLights          =  88
    RaytraceScene            =  89
    LoadVideo                =  90
    PlayVideo                =  91
    DrawVideoFrame           =  92
    VideoFinished            =  93
    PauseVideo               =  94
    StopVideo                =  95
    VideoDecodeCvf2          =  96
    SpuStereoRing            =  97
    ReadFileSectors          =  98
    Panic                    =  99
    DrawQuad                 = 100
    GLBegin                  = 101
    GLEnd                    = 102
    GLVertex                 = 103
    GLColor                  = 104
    GLTexCoord               = 105
    GLPushMatrix             = 106
    GLPopMatrix              = 107
    GLTranslate              = 108
    GLRotate                 = 109
    GLScale                  = 110
    GLLoadIdentity           = 111
    McGetInfo                = 112
    McFormat                 = 113
    McWriteIconSys           = 114
    BlockReadSectors         = 115
    BlockWriteSectors        = 116
    Fat32Format              = 117
    Fat32FreeSpaceKB         = 118
    EyeToyControl            = 119
    ArrayNew                 = 120
    ArrayGet                 = 121
    ArraySet                 = 122
    ArrayPush                = 123
    ArrayPop                 = 124
    ArraySize                = 125
    ArrayClear               = 126
    HashKeys                 = 127
    HashValues               = 128
    HashSize                 = 129
    StaticArrayNew           = 130
    StaticArrayGet           = 131
    StaticArraySet           = 132
    StaticArraySize          = 133
    HashNew                  = 134
    HashGet                  = 135
    HashGetNil               = 136
    HashSet                  = 137
    HashDelete               = 138
    HashHasKey               = 139
    MemoryIONew              = 140
    MemoryIOWriteByte        = 141
    MemoryIOWrite            = 142
    MemoryIOPuts             = 143
    MemoryIOToS              = 144
    MemoryIORewind           = 145
    MemoryIOPos              = 146
    MemoryIOSize             = 147
    MemoryIOClear            = 148
    ArrayDeleteAt            = 149
    ObjectNew                = 150
    ObjectGetField           = 151
    ObjectSetField           = 152
    StructCopy               = 153
    GCStats                  = 154
    PointerMallocAtomic      = 155
    PointerGetU8             = 156
    PointerSetU8             = 157
    PointerGetU16            = 158
    PointerSetU16            = 159
    PointerMalloc            = 160
    PointerGet               = 161
    PointerSet               = 162
    PointerOffset            = 163
    PointerAddress           = 164
    PointerNew               = 165
    BoxNew                   = 166
    BoxUnbox                 = 167
    PointerFree              = 168
    PointerMallocBytes       = 169
    TypeIsA                  = 170
    TypeAsCast               = 171
    ExcPush                  = 172
    ExcPop                   = 173
    ExcRaise                 = 174
    ProcNew                  = 175
    ProcCall                 = 176
    StructEq                 = 177
    SpaceshipCmp             = 178
    ExcGetCurrent            = 179
    ContextSet               = 180
    ContextClear             = 181
    MemoryStats              = 182
    GCEnable                 = 183
    GCDisable                = 184
    GCCycle                  = 185
    StringStrip              = 186
    StringDowncase           = 187
    StringUpcase             = 188
    StringIncludes           = 189
    RegexNew                 = 190
    RegexMatch               = 191
    StringStartsWith         = 192
    StringEndsWith           = 193
    StringSplit              = 194
    StringConcat             = 195
    ToString                 = 196
    StringSize               = 197
    StringSlice              = 198
    StringReplace            = 199
    StringByteAt             = 200
    StringToI                = 201
    StringToF                = 202
    StringChomp              = 203
    ArraySort                = 204
    MathSin                  = 205
    MathCos                  = 206
    MathTan                  = 207
    MathAtan2                = 208
    MathPow                  = 209
    VU0BatchTransform        = 210
    VU0BatchDot              = 211
    UsbPollHid               = 212
    UsbKeyQuery              = 213
    UsbMouseQuery            = 214
    VU0VerletIntegrate       = 215
    SpatialGridStep          = 216
    VU0Verlet3DIntegrate     = 217
    Verlet3DSolveConstraints = 218
    VU0ParticleStep3D        = 219
    AudioPlayCDDA            = 220
    AudioStopCDDA            = 221
    AudioGetCDDAStatus       = 222
    AudioSetVolume           = 223
    AudioSeekStream          = 224
    AudioPauseStream         = 225
    AudioResumeStream        = 226
    SpuUploadRaw             = 227
    SpuVoiceControl          = 228
    AudioPlayLbaStream       = 229
    DrawRectangleRotated     = 230
    DrawRoundedRectangle     = 231
    DrawTextRotated          = 232
    AudioUnloadSound         = 233
    AudioGetFreeMemory       = 234
    ComputeDispatch          = 235
    ComputeSync              = 236
    DrawTexturePro           = 237
    PointerGetI8             = 238
    PointerGetI16            = 239
    GSFlushParticles3D       = 240
    LoadPalette              = 241
    SetPalette               = 242
    RtcSeed                  = 243
    SetViewport              = 244
    CpuCycleCount            = 245
    CdvdSeekEntropy          = 246
    NetMacString             = 247
    NetConfigure             = 248
    NetGetIpString           = 249
    UdpOpen                  = 250
    UdpSendTo                = 251
    UdpRecv                  = 252
    TcpConnect               = 253
    TcpSend                  = 254
    TcpRecvOrClose           = 255
  end

  # Type discriminator identifiers for runtime `is_a?` and `as` type introspection.
  #
  # ```
  # Citrine::TypeKind::String.value # => 0xF005
  # ```
  enum TypeKind : UInt32
    Nil         = 0xF001_u32
    Bool        = 0xF002_u32
    Int32       = 0xF003_u32
    Float32     = 0xF004_u32
    String      = 0xF005_u32
    Array       = 0xF006_u32
    StaticArray = 0xF007_u32
    Pointer     = 0xF008_u32
    Box         = 0xF009_u32
    Enum        = 0xF010_u32
    Vector2     = 0xF020_u32
    Regex       = 0xF021_u32
    MemoryIO    = 0xF022_u32
    Channel     = 0xF023_u32
    Hash        = 0xF024_u32
    Proc        = 0xF025_u32
    Slice       = 0xF026_u32
  end

  # Primitive rasterization topologies for Citrine GL immediate-mode rendering (`Citrine::GL.begin`).
  #
  # ```
  # Citrine::GL.begin(Citrine::GLMode::Triangles)
  # Citrine::GL.color(1.0, 0.0, 0.0, 1.0)
  # Citrine::GL.vertex(0.0, 1.0, 0.0)
  # Citrine::GL.end
  # ```
  enum GLMode : UInt8
    Points        = 0
    Lines         = 1
    LineStrip     = 2
    LineLoop      = 3
    Triangles     = 4
    TriangleStrip = 5
    TriangleFan   = 6
    Quads         = 7
  end

  # Hardware PlayStation 2 Graphics Synthesizer `ALPHA_1` (`((A - B) * C >> 7) + D`) blend presets.
  enum BlendMode : UInt8
    Opaque      = 0
    Alpha       = 1
    Additive    = 2
    Subtractive = 3
    FixedMix    = 4
    DestAlpha   = 5
    PureAdd     = 6
    Difference  = 7
  end

  # Sony PlayStation 2 DualShock 2 controller buttons.
  #
  # Bit indices corresponding to the SIO2 serial peripheral interface button packet.
  #
  # ```
  # if Citrine.button_pressed?(Citrine::Button::Cross)
  #   player_jump
  # end
  # ```
  enum Button : UInt8
    Select   =  0
    L3       =  1
    R3       =  2
    Start    =  3
    Up       =  4
    Right    =  5
    Down     =  6
    Left     =  7
    L2       =  8
    R2       =  9
    L1       = 10
    R1       = 11
    Triangle = 12
    Circle   = 13
    Cross    = 14
    Square   = 15

    SELECT   = Select
    START    = Start
    UP       = Up
    RIGHT    = Right
    DOWN     = Down
    LEFT     = Left
    TRIANGLE = Triangle
    CIRCLE   = Circle
    CROSS    = Cross
    SQUARE   = Square
  end

  # 32-bit packed RGBA color representation for Graphic Synthesizer registers.
  #
  # ```
  # red = Citrine::ColorVal.new(255_u8, 0_u8, 0_u8)
  # puts red.to_u32 # => 0xFF0000FF
  # ```
  struct ColorVal
    property r : UInt8
    property g : UInt8
    property b : UInt8
    property a : UInt8

    def initialize(@r : UInt8, @g : UInt8, @b : UInt8, @a : UInt8 = 255_u8)
    end

    # Converts RGBA components into a 32-bit packed unsigned integer word.
    def to_u32 : UInt32
      (@r.to_u32) | (@g.to_u32 << 8) | (@b.to_u32 << 16) | (@a.to_u32 << 24)
    end
  end

  # 2D floating-point vector with single-precision coordinates.
  #
  # ```
  # pos = Citrine::Vec2Val.new(320.0_f32, 224.0_f32)
  # puts pos.x # => 320.0
  # puts pos.y # => 224.0
  # ```
  struct Vec2Val
    property x : Float32
    property y : Float32

    def initialize(@x : Float32, @y : Float32)
    end
  end
end
