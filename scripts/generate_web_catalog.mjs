// =============================================================================
// Citrine Web Studio — Basic + Advanced Examples & CC0 Asset Library Bundler
// =============================================================================
// Scans `Z:\citrine\examples\basic\*`, `Z:\citrine\examples\advanced\*`, and
// `Z:\citrine\assets\cc0_library`:
//   - Strictly enforces ZERO external references outside `Z:\citrine`
//   - Embeds all `.cr` / `.txt` / `.mtl` text sources in `examples_catalog.generated.js`
//   - Stages binary media files ONCE (deduplicated by SHA-256) into `<outDir>/media/`
//     so they are fetched lazily on demand when a user loads a media example or
//     picks an item from the `[ + CC0 ASSET LIBRARY ]` modal!
//   - Applies lean default presets to heavy viewer examples (`01_optical_music_player`,
//     `03_multi_format_model_viewer`, `04_pan_unicode_font_explorer`) while keeping
//     optional full-album / extra asset mounts one click away in the `Assets` tab.
//   - Bundles sibling `COV1` overlay sources into `14_dynamic_overlay_screensaver_menu`
//     so all 85 examples (`59 basic + 26 advanced`) build self-contained in Web Studio.
// =============================================================================

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const outWebDir = path.resolve(process.argv[2] || path.join(repoRoot, 'web'));
const mediaOutDir = path.join(outWebDir, 'media');
const jsOutDir = path.join(outWebDir, 'js');

fs.mkdirSync(mediaOutDir, { recursive: true });
fs.mkdirSync(jsOutDir, { recursive: true });

const TEXT_EXTS = new Set([
  '.cr', '.c', '.cc', '.cpp', '.cxx', '.h', '.hh', '.hpp', '.hxx', '.inl',
  '.yml', '.yaml', '.txt', '.md', '.mtl', '.srt',
]);
const SKIP_EXTS = new Set(['.cbc', '.cbcsym', '.elf', '.iso', '.exe', '.dll', '.pdb', '.o', '.a', '.lib', '.stamp', '.ovl']);

// -----------------------------------------------------------------------------
// 1. Metadata: 87 Basic Crystal 1.22 & PS2 Console Examples (`examples/basic/*`)
// -----------------------------------------------------------------------------
const BASIC_META = {
  // Chapter 1 — Program & Comments
  '01_the_program': { title: '01 · The Program', tier: '1 · Program & Comments', badge: 'Top-Level & puts', summary: 'Top-level Crystal program execution and debug output terminal printing via puts.' },
  '02_comments_and_docs': { title: '02 · Comments & Documenting Code', tier: '1 · Program & Comments', badge: '# Doc Comments', summary: 'Single-line # comments and leading declaration doc comments.' },
  // Chapter 2 — Literals
  '03_nil_literal': { title: '03 · Nil Literal', tier: '2 · Literals', badge: 'nil', summary: 'Representing the explicit absence of a value safely with Nil and .nil?.' },
  '04_bool_literal': { title: '04 · Bool Literal', tier: '2 · Literals', badge: 'true / false', summary: 'Boolean true and false literals and logical negation with !.' },
  '05_integer_literals': { title: '05 · Integer Literals', tier: '2 · Literals', badge: '0x / 0b / _u32', summary: 'Underscore grouping, hex/binary/octal prefixes, and explicit width suffixes.' },
  '06_float_literals': { title: '06 · Float Literals', tier: '2 · Literals', badge: 'Float32 (_f32)', summary: 'Hardware single-precision _f32 floats and scientific exponent notation.' },
  '07_char_literal': { title: '07 · Char Literal', tier: '2 · Literals', badge: 'Char & \\u{...}', summary: '21-bit Unicode character literals, \\u{...} escapes, and .ord codepoints.' },
  '08_string_literal': { title: '08 · String Literal', tier: '2 · Literals', badge: 'Interpolation & Heredoc', summary: 'UTF-8 strings, "#{...}" interpolation, %q(...) raw strings, and <<-HEREDOC.' },
  '09_symbol_literal': { title: '09 · Symbol Literal', tier: '2 · Literals', badge: ':symbol', summary: 'Compile-time interned :symbol identifiers and O(1) identity equality.' },
  '10_array_literal': { title: '10 · Array Literal', tier: '2 · Literals', badge: 'Array & %w(...)', summary: 'Dynamic [...] arrays, %w(...) word lists, and typed empty [] of T arrays.' },
  '11_hash_literal': { title: '11 · Hash Literal', tier: '2 · Literals', badge: 'Hash {k => v}', summary: 'Key-value {"k" => v} dictionary literals and typed empty {} of K => V.' },
  '12_range_literal': { title: '12 · Range Literal', tier: '2 · Literals', badge: 'a..b vs a...b', summary: 'Inclusive (..) and exclusive (...) Range intervals and membership tests.' },
  '13_regex_literal': { title: '13 · Regex Literal', tier: '2 · Literals', badge: '/pattern/', summary: 'Regular expression /.../ literals, .matches?, and =~ byte-offset matching.' },
  '14_tuple_literal': { title: '14 · Tuple Literal', tier: '2 · Literals', badge: 'Tuple {a, b}', summary: 'Fixed-size stack-allocated heterogeneous positional Tuple literals.' },
  '15_named_tuple_literal': { title: '15 · NamedTuple Literal', tier: '2 · Literals', badge: '{key: val}', summary: 'Compile-time symbol-keyed NamedTuple records with zero hash overhead.' },
  '16_proc_literal': { title: '16 · Proc Literal', tier: '2 · Literals', badge: '->(x) { ... }', summary: 'First-class function literals (->) and invoking them with .call.' },
  // Chapter 3 — Assignment & Variables
  '17_assignment': { title: '17 · Assignment', tier: '3 · Assignment & Variables', badge: '=, Swap, +=, ||=', summary: 'Single =, parallel assignment, atomic variable swap (a, b = b, a), +=, and ||=.' },
  '18_local_variables': { title: '18 · Local Variables', tier: '3 · Assignment & Variables', badge: 'Type Re-Binding', summary: 'Implicit local variable creation and type re-binding across reassignments.' },
  // Chapter 4 — Control Expressions & Cooperative Concurrency
  '19_truthy_and_falsey': { title: '19 · Truthy & Falsey Values', tier: '4 · Control & Concurrency', badge: 'false & nil Only', summary: 'Only false and nil are falsey in Crystal—0 and "" evaluate as truthy.' },
  '20_if_expression': { title: '20 · if Expression', tier: '4 · Control & Concurrency', badge: 'if / elsif / ? :', summary: 'Value-returning if/elsif/else expressions, suffix if, and ternary ? :.' },
  '21_if_type_narrowing': { title: '21 · if Type Narrowing', tier: '4 · Control & Concurrency', badge: 'if var / is_a?', summary: 'Automatic flow-sensitive nil and union narrowing inside if guards.' },
  '22_unless_expression': { title: '22 · unless Expression', tier: '4 · Control & Concurrency', badge: 'unless', summary: 'Block unless ... else ... end and trailing suffix unless guards.' },
  '23_case_expression': { title: '23 · case Expression', tier: '4 · Control & Concurrency', badge: 'case / when', summary: 'Pattern dispatch over exact values and Range intervals with case/when.' },
  '24_while_break_next': { title: '24 · while, break & next', tier: '4 · Control & Concurrency', badge: 'while / break / next', summary: 'Looping with while, skipping iterations via next, and exiting early via break.' },
  '25_until_loop': { title: '25 · until Loop', tier: '4 · Control & Concurrency', badge: 'until', summary: 'Repeating a loop body until a termination condition becomes truthy.' },
  '26_logical_and_or': { title: '26 · Logical && and ||', tier: '4 · Control & Concurrency', badge: '&& and ||', summary: 'Short-circuit boolean operators and their value-returning semantics.' },
  '27_fiber_swapping': { title: '27 · Cooperative Fiber Swapping', tier: '4 · Control & Concurrency', badge: 'spawn & Fiber.yield', summary: 'Spawning cooperative Fiber coroutines and explicitly swapping execution.' },
  '28_select_and_channels': { title: '28 · select & Channels', tier: '4 · Control & Concurrency', badge: 'select / Channel(T)', summary: 'Typed Channel(T) message passing multiplexed with non-blocking select.' },
  // Chapter 5 — Requiring Files
  '29_requiring_files': { title: '29 · Requiring Files', tier: '5 · Requiring Files', badge: 'require "./..."', summary: 'Splitting Crystal code across files with deduplicated relative require.' },
  // Chapter 6 — Types and Methods
  '30_everything_is_an_object': { title: '30 · Everything is an Object', tier: '6 · Types & Methods', badge: 'Unified Objects', summary: 'Calling methods uniformly on integers, booleans, and primitive values.' },
  '31_classes_and_ivar': { title: '31 · Classes & Instance Variables', tier: '6 · Types & Methods', badge: 'class & @ivar', summary: 'Defining a class, initialize(@ivar), getter, and property accessors.' },
  '32_union_types': { title: '32 · Union Types', tier: '6 · Types & Methods', badge: 'Int32 | String', summary: 'Compile-time Union Types inferred automatically across conditional branches.' },
  '33_method_overloading': { title: '33 · Method Overloading', tier: '6 · Types & Methods', badge: 'Overloading', summary: 'Compile-time method dispatch overloaded by parameter type and arity.' },
  '34_default_and_named_args': { title: '34 · Default & Named Arguments', tier: '6 · Types & Methods', badge: 'Named Args', summary: 'Default parameter values combined with self-documenting named arguments.' },
  '35_splats_and_tuples': { title: '35 · Splats & Tuples', tier: '6 · Types & Methods', badge: '*args Splat', summary: 'Variadic *args parameter packing and *tuple call-site unpacking.' },
  '36_type_restrictions_and_return': { title: '36 · Type Restrictions & Return Types', tier: '6 · Types & Methods', badge: ': ReturnType', summary: 'Enforcing parameter type restrictions and explicit method return contracts.' },
  '37_custom_operators': { title: '37 · Custom Operators', tier: '6 · Types & Methods', badge: 'def + / == / []', summary: 'Defining operator methods (+, ==, []) directly on user-defined types.' },
  '38_method_visibility': { title: '38 · Method Visibility', tier: '6 · Types & Methods', badge: 'private / protected', summary: 'Encapsulating internal helpers with private and protected visibility.' },
  '39_inheritance_and_super': { title: '39 · Inheritance & super', tier: '6 · Types & Methods', badge: '< Parent & super', summary: 'Subclassing with <, overriding methods, and delegating via super.' },
  '40_virtual_and_abstract_types': { title: '40 · Virtual & Abstract Types', tier: '6 · Types & Methods', badge: 'abstract class', summary: 'Enforcing abstract def contracts and polymorphic array dispatch.' },
  '41_class_methods_and_vars': { title: '41 · Class Methods & Class Variables', tier: '6 · Types & Methods', badge: 'def self. & @@var', summary: 'Type-level def self. methods and shared @@class_variable state.' },
  '42_finalize_destructor': { title: '42 · finalize Destructor', tier: '6 · Types & Methods', badge: 'def finalize', summary: 'Object lifecycle cleanup hook defined via def finalize.' },
  '43_modules_include_extend': { title: '43 · Modules (include & extend)', tier: '6 · Types & Methods', badge: 'module Mixins', summary: 'Sharing instance methods with include and type-level methods with extend.' },
  '44_generics': { title: '44 · Generics', tier: '6 · Types & Methods', badge: 'class Cell(T)', summary: 'Parametric generic types specialized for concrete type arguments.' },
  '45_structs_value_semantics': { title: '45 · Structs & Value Semantics', tier: '6 · Types & Methods', badge: 'struct vs class', summary: 'Stack/value copy semantics of struct contrasted with reference class.' },
  '46_constants': { title: '46 · Constants', tier: '6 · Types & Methods', badge: 'MODULE::CONST', summary: 'Top-level and module-namespaced compile-time constants.' },
  '47_enums_and_flags': { title: '47 · Enums & @[Flags]', tier: '6 · Types & Methods', badge: 'enum & @[Flags]', summary: 'Symbolic enums, auto-generated ? predicates, and @[Flags] bitmasks.' },
  '48_blocks_and_yield': { title: '48 · Blocks & yield', tier: '6 · Types & Methods', badge: 'yield', summary: 'Zero-allocation inline code blocks invoked via yield.' },
  '49_captured_blocks_and_closures': { title: '49 · Captured Blocks & Closures', tier: '6 · Types & Methods', badge: '&block Closure', summary: 'Capturing &block as a Proc, forwarding it, and closing over local state.' },
  '50_type_alias': { title: '50 · Type alias', tier: '6 · Types & Methods', badge: 'alias', summary: 'Naming composite tuple and union types cleanly with alias.' },
  '51_exception_handling': { title: '51 · Exception Handling', tier: '6 · Types & Methods', badge: 'raise / rescue / ensure', summary: 'Throwing custom Exceptions and recovering with begin/rescue/ensure.' },
  // Chapter 7 — Type Reflection
  '52_type_reflection': { title: '52 · Type Reflection', tier: '7 · Type Reflection', badge: 'is_a? / as? / typeof', summary: 'Inspecting and casting types via is_a?, nil?, responds_to?, as, as?, and typeof.' },
  // Chapter 8 — Macros & Annotations
  '53_macros': { title: '53 · Macros', tier: '8 · Macros & Annotations', badge: 'macro & {% for %}', summary: 'Compile-time AST code generation using macro, {{ ... }}, and {% for %}.' },
  '54_macro_hooks_and_hygiene': { title: '54 · Macro Hooks & Hygiene', tier: '8 · Macros & Annotations', badge: 'inherited & %var', summary: 'Automatic macro inherited hooks and collision-free %temp fresh variables.' },
  '55_annotations': { title: '55 · Annotations', tier: '8 · Macros & Annotations', badge: '@[Annotation]', summary: 'Declaring custom annotation types and attaching @[...] metadata.' },
  '56_macro_ivar_introspection': { title: '56 · Macro Ivar Introspection', tier: '8 · Macros & Annotations', badge: '@type.instance_vars', summary: 'Iterating @type.instance_vars for field names, static types, and default values.' },
  '57_macro_method_introspection': { title: '57 · Macro Method Introspection', tier: '8 · Macros & Annotations', badge: '@type.methods', summary: 'Inspecting @type.methods signatures, typed arguments, return types, and visibility.' },
  '58_annotated_fields_recovery': { title: '58 · Annotated Fields Recovery', tier: '8 · Macros & Annotations', badge: 'ivar.annotation', summary: 'Tagging instance variables with @[...] and recovering metadata in compile-time codecs.' },
  '59_annotated_methods_recovery': { title: '59 · Annotated Methods & Stacks', tier: '8 · Macros & Annotations', badge: 'm.annotations', summary: 'Recovering primary and stacked @[...] method annotations via macro finished.' },
  '60_macro_compile_time_accumulators': { title: '60 · Macro Accumulators & IDs', tier: '8 · Macros & Annotations', badge: '{% var = ... %}', summary: 'Compile-time macro variables, bitmask accumulation, and .id/.upcase/.camelcase transforms.' },
  '61_nested_macro_block_dsl_peeling': { title: '61 · Nested Block AST Peeling', tier: '8 · Macros & Annotations', badge: 'block.body AST', summary: 'Peeling nested do ... end block ASTs (Expressions & Call) into flat compile-time tables.' },
  '62_macro_rpc_service_generator': { title: '62 · Compile-Time @[RPC] Router', tier: '8 · Macros & Annotations', badge: '@[RPC] Codegen', summary: 'Synthesizing typed RPC client packet packers and a case server router from @[RPC] methods.' },
  '63_operator_overloading_and_tilde_ast_dsl': { title: '63 · <<, >>, ~ Ops & AST Peeling', tier: '8 · Macros & Annotations', badge: 'def ~ / << / >>', summary: 'Overloading prefix ~ and infix <</>> operators plus peeling operator chains in macros.' },
  // Chapter 9 — Low-Level Primitives & Compile-Time Flags
  '64_pointers_and_pointerof': { title: '64 · Pointers & pointerof', tier: '9 · Low-Level & Flags', badge: 'pointerof(var)', summary: 'Taking typed Pointer(T) addresses with pointerof and dereferencing .value.' },
  '65_sizeof_alignof_offsetof': { title: '65 · sizeof, alignof & offsetof', tier: '9 · Low-Level & Flags', badge: 'sizeof / offsetof', summary: 'Static memory layout queries (sizeof, instance_sizeof, alignof, offsetof) & uninitialized.' },
  '66_inline_assembly': { title: '66 · Inline MIPS R5900 Assembly', tier: '9 · Low-Level & Flags', badge: 'asm("...")', summary: 'Embedding raw PlayStation 2 MIPS R5900 instructions directly via asm.' },
  '67_compile_time_flags': { title: '67 · Compile-Time Flags', tier: '9 · Low-Level & Flags', badge: 'flag?(:ps2)', summary: 'Architecture and build-profile conditional compilation via {% if flag?(...) %}.' },
  // Chapter 10 — Generics, Advanced Idioms & DSLs
  '68_generic_inheritance_and_modules': { title: '68 · Generic Inheritance & Modules', tier: '10 · Generics & Idioms', badge: 'module M(T) & < Base(T)', summary: 'Parametric module M(T) mixins, abstract class Base(T), generic subclassing, super & is_a?.' },
  '69_generic_factories_numeric_and_variadic': { title: '69 · Generic Factories, N & *T', tier: '10 · Generics & Idioms', badge: 'Result(T,E) / *T / forall', summary: 'Generic def self.ok factories, numeric FixedRing(T, N), variadic *T generics & forall methods.' },
  '70_with_yield_receiver_dsl': { title: '70 · with ... yield Receiver DSLs', tier: '10 · Generics & Idioms', badge: 'with obj yield', summary: 'Default-receiver block DSLs across classes, modules, and IO::Memory preserving lexical self/@ivar.' },
  '71_short_block_and_proc_pointers': { title: '71 · Short Blocks & Proc Pointers', tier: '10 · Generics & Idioms', badge: '&.method & ->fn', summary: 'Concise &.method / &.op(x) block forwarding and ->fn(Type) bound/free Proc pointers.' },
  '72_exhaustive_case_in_and_implicit_obj': { title: '72 · Exhaustive case ... in', tier: '10 · Generics & Idioms', badge: 'case / in & when .pred?', summary: 'Compile-time exhaustive case/in over enums and unions plus implicit-receiver when .pred?.' },
  '73_records_delegation_and_accessors': { title: '73 · record, delegate & Equality', tier: '10 · Generics & Idioms', badge: 'record & delegate', summary: 'Immutable record structs (.copy_with), delegate forwarding, def_equals_and_hash & getter?/property!.' },
  '74_double_splats_and_destructuring': { title: '74 · Double-Splats & Destructuring', tier: '10 · Generics & Idioms', badge: '**opts & |(a, b)|', summary: 'Capturing and forwarding **opts keyword arguments alongside tuple block destructuring.' },
  '75_previous_def_and_method_wrapping': { title: '75 · previous_def & Method Rescue', tier: '10 · Generics & Idioms', badge: 'previous_def', summary: 'Wrapping reopened class and top-level methods via previous_def plus method-level rescue/ensure.' },
  '76_method_missing_and_module_hooks': { title: '76 · method_missing & Module Hooks', tier: '10 · Generics & Idioms', badge: 'macro method_missing', summary: 'Compile-time macro method_missing(call) dispatchers and included / extended / inherited hooks.' },
  // Chapter 11 — PS2 Memory, Overlays & Coprocessors
  '77_arena_and_ps2_memory_tiers': { title: '77 · arena & PS2 Memory Tiers', tier: '11 · PS2 Memory & Overlays', badge: 'arena do ... end', summary: 'Zero-leak Tier-2 arena blocks, @[ScratchOnly] structs, Pointer.open RAII & live EE heap telemetry.' },
  '78_overlay_and_overlays_dsl': { title: '78 · overlay & overlays COV1 DSL', tier: '11 · PS2 Memory & Overlays', badge: 'overlay / overlays', summary: 'Console-only dynamic COV1 MIPS R5900 code overlays hot-swapped with seed and typed shared state.' },
  '79_native_descriptors_and_binary_io': { title: '79 · native_descriptor! & Binary I/O', tier: '11 · PS2 Memory & Overlays', badge: 'native_descriptor!', summary: '16-byte-aligned C-ABI hardware descriptors and zero-pointer BinaryReader stream parsing.' },
  '80_ps2_telemetry_rtc_and_vu0_simd': { title: '80 · PS2 Telemetry, RTC & VU0 SIMD', tier: '11 · PS2 Memory & Overlays', badge: 'System + RTC + VU0', summary: 'Emotion Engine / SPU2 / VRAM telemetry, Mechacon BCD Real-Time Clock & COP2 VU0 SIMD math.' },
  // Chapter 12 — PS2 Optical Disc, Storage, USB, Network & EyeToy
  '81_embed_and_read_txt_from_disc': { title: '81 · Embed & Read .txt from Disc', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'embed_file + cdrom0:', summary: 'Embedding loose ISO-9660 and ASSETS.PAK .txt files at compile time and reading them from disc.' },
  '82_disc_pak_vfs_and_sector_io': { title: '82 · Disc .PAK VFS & Sector DMA', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'DISC.TOC + 2048B LBA', summary: 'Inspecting disc_files, resolving physical 2,048B optical LBAs, and raw VFS.read_sectors DMA.' },
  '83_memory_card_saves': { title: '83 · Memory Card (mc0:) Saves', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'mc0: + icon.sys', summary: 'Console-only 8 MB MagicGate Memory Card formatting, Shift-JIS PS2D icon.sys & save verification.' },
  '84_hdd_ata_and_fat32': { title: '84 · Expansion Bay HDD (hdd0:)', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'ATA DMA8 + FAT32', summary: 'DEV9 ATA IDENTIFY, raw 512-byte LBA28 sector DMA, and FAT32 hdd0:/ formatting & File/Dir I/O.' },
  '85_usb_storage_hid_and_firewire': { title: '85 · USB (mass:, HID) & FireWire', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'OHCI USB + i.LINK', summary: 'OpenHCI 1.0 USB enumeration (HID Keyboard/Mouse, mass:/ FAT32 flash) & CXD3222 FireWire probe.' },
  '86_network_smap_ethernet': { title: '86 · Network SMAP Ethernet & UDP', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'SMAP IPv4 + UDP', summary: 'DEV9 SMAP 10/100 Ethernet MAC discovery, IPv4 configuration, and UDPSocket packet transmission.' },
  '87_eyetoy_usb_camera_and_mic': { title: '87 · Sony EyeToy USB Camera & Mic', tier: '12 · PS2 Disc, I/O & EyeToy', badge: 'OV519 + OV7648 + Mic', summary: 'Bare-metal Sony EyeToy USB camera driver: OV7648 I2C sensor, LED, JPEG video & 16 kHz mic PCM.' },
  // Chapter 13 — Embedded Zero-CLI C-ABI, C/C++ Interop & Systems Primitives
  '88_c_abi_inline_c_functions': { title: '88 · In-Process C17 & C-ABI Functions', tier: '13 · Embedded C-ABI & C/C++', badge: '@[Link] + Clang C17', summary: 'In-process Clang 24 MIPS R5900 C17 compilation, COP1 Float32 args, 6-arg O32 stack calls, libc/libm & extern globals.' },
  '89_c_abi_structs_unions_and_packed': { title: '89 · C Structs, @[Packed] & Unions', tier: '13 · Embedded C-ABI & C/C++', badge: 'struct / @[Packed] / union', summary: 'Exact 32-bit MIPS O32 struct & union layouts, @[Packed] unaligned R5900 loads, inline T[N] arrays & offsetof.' },
  '90_c_abi_callbacks_and_fun_exports': { title: '90 · C Callbacks & Exported fun', tier: '13 · Embedded C-ABI & C/C++', badge: 'Proc#pointer + fun', summary: 'Two-way C <-> Crystal calls: exported top-level Crystal fun, qsort Proc comparators & C struct function pointers.' },
  '91_c_abi_cpp_via_c_header_bridge': { title: '91 · C++17 via extern "C" Header Bridge', tier: '13 · Embedded C-ABI & C/C++', badge: 'C++17 + extern "C"', summary: 'Freestanding C++17 BiquadFilter class (.init_array, new/delete, double design) wrapped in an extern "C" header for Crystal lib.' },
  '92_fixed_point_q16_16_hardware_math': { title: '92 · Hardware Q16.16 FixedPoint Math', tier: '13 · Embedded C-ABI & C/C++', badge: 'FixedPoint Q16.16', summary: 'Deterministic signed Q16.16 FixedPoint arithmetic (R5900 mult HI:LO mul16 & 64-by-32 div16) with sub-texel precision.' },
  '93_c_abi_spu2_pcm_synth_stream': { title: '93 · C FM Synth -> SPU2 PcmStream', tier: '13 · Embedded C-ABI & C/C++', badge: 'C17 FM + SPU2 Ring', summary: 'Real-time 60 FPS C17 2-operator stereo FM synthesizer streaming 22,050 Hz PCM onto SPU2 Voices 22 & 23 + GS oscilloscope.' },
};

// -----------------------------------------------------------------------------
// 2. Metadata: 26 Advanced PS2 Applications & Showcases (`examples/advanced/*`)
// -----------------------------------------------------------------------------
const ADVANCED_META = {
  // Apps & Media Viewers
  '01_optical_music_player': { title: '01 · Moonrise Optical Music Player', tier: 'Apps & Media Viewers', badge: 'SPU2 Stereo .CAS', summary: 'Spotify-style SPU2 stereo ADPCM optical player, 512x512 cover art & pan-Unicode UI.' },
  '02_dvd_cinema_video_player': { title: '02 · DVD Cinema CVF2 Video Player', tier: 'Apps & Media Viewers', badge: 'CVF2 + Subtitles', summary: 'CVF2 PSMCT16 Bayer video + SPU2 stereo ring + .csub multi-track subtitles & chapters.' },
  '03_multi_format_model_viewer': { title: '03 · Multi-Format 3D Model Viewer', tier: 'Apps & Media Viewers', badge: '6-Format CBM2', summary: '6-format 3D disc packer (.glb/.gltf/.obj/.fbx/.dae/.stl) & Gouraud turntable studio.' },
  '04_pan_unicode_font_explorer': { title: '04 · Pan-Unicode & Bitmap Font Explorer', tier: 'Apps & Media Viewers', badge: '11-Format CBF2', summary: 'Vector/CFF/WOFF/BMFont/BDF/CJK font baker with 8x pixel-grid loupe inspector.' },
  // Hardware & UI Tools
  '05_dualshock2_diagnostic_suite': { title: '05 · DualShock 2 Diagnostic Suite', tier: 'Hardware & UI Tools', badge: 'Pad + Dual Rumble', summary: 'Multi-port DualShock 2 analog telemetry, 16-button matrix & dual rumble motor test.' },
  '06_memory_card_save_manager': { title: '06 · Memory Card (mc0:) Save Manager', tier: 'Hardware & UI Tools', badge: 'mc0: + icon.sys', summary: 'Sony 8 MB MagicGate save manager with PS2D icon.sys generation & CRC checksums.' },
  '07_immediate_mode_console_ui': { title: '07 · Immediate-Mode Console GUI', tier: 'Hardware & UI Tools', badge: 'Citrine::UI', summary: 'Gamepad-navigable panels, sliders, checkboxes, progress bars & live telemetry.' },
  // Games & Engine Subsystems
  '08_crystal_vanguard_shmup': { title: '08 · Crystal Vanguard Arcade Shmup', tier: 'Games & Subsystems', badge: '60 FPS Game + VAG', summary: 'Complete vertical space shooter with cooperative wave AI & SPU2 .vag SFX.' },
  '09_open_world_zone_streaming': { title: '09 · Open-World Zone PAK & FMV', tier: 'Games & Subsystems', badge: 'LBA Zone Replica', summary: 'Zero-gap side-by-side .PAK LBA zone replication, scoped VRAM & CVF1 intro FMV.' },
  '10_box2d_rigid_body_physics': { title: '10 · Box2D Rigid-Body Physics', tier: 'Games & Subsystems', badge: 'SAT + Raycast', summary: '2D SAT collision manifolds, sequential impulse solver, gravity toggle & raycasting.' },
  '11_procedural_3d_meshes_and_materials': { title: '11 · 3D Materials, Alpha & Model Lab', tier: 'Games & Subsystems', badge: 'Materials + Alpha + GLB/OBJ', summary: 'Procedural 3D meshes, CC0 .png/.glb/.obj importing, UV tiling & GS cutout/glass/additive transparency.' },
  '12_draw2d_affine_creative_coding': { title: '12 · Draw2D Affine Creative Coding', tier: 'Games & Subsystems', badge: 'Draw2D Matrix', summary: 'Scoped 2D affine transform stack, rotated text/cards & geometric star mandalas.' },
  '13_vu1_shaders_and_gs_postfx': { title: '13 · VU1 Shaders & GS Post-FX', tier: 'Games & Subsystems', badge: 'VU1 + CLUT + Bloom', summary: 'Wave vertex deformation, 4 hardware GS CLUT palette presets, glitch & bloom passes.' },
  // Dynamic Overlays & 3D Hardware Showcases
  '14_dynamic_overlay_screensaver_menu': { title: '14 · Dynamic COV1 Overlay Menu', tier: 'Dynamic Overlays & 3D', badge: '11 COV1 .OVLs', summary: 'Hot-swaps all 11 3D showcases (15..25) on demand as zero-leak MIPS R5900 COV1 overlays.' },
  '15_verlet_windmill_chamber': { title: '15 · Verlet Windmill Chamber', tier: 'Dynamic Overlays & 3D', badge: 'Verlet + Fibers', summary: 'Deterministic fixed-timestep 2D Verlet particle chamber with rotating windmill blades.' },
  '16_3d_verlet_cloth_and_spheres': { title: '16 · 3D Verlet Cloth & Spheres', tier: 'Dynamic Overlays & 3D', badge: 'COP2 VU0 Cloth', summary: 'Real-time 3D cloth aerodynamic constraint solver colliding against moving spheres.' },
  '17_vu0_particle_nova': { title: '17 · VU0 SIMD Particle Nova', tier: 'Dynamic Overlays & 3D', badge: '128-bit VU0 SIMD', summary: 'Hardware COP2 VU0 macro-mode 128-bit SIMD gravitational particle nova.' },
  '18_win95_3d_pipes': { title: '18 · Classic 3D Pipes Screensaver', tier: 'Dynamic Overlays & 3D', badge: '3D Mesh Builder', summary: 'Procedural 3D cylinder & ball-joint pipe builder with hardware GS specular shading.' },
  '19_win95_3d_maze': { title: '19 · Classic 3D Maze Walker', tier: 'Dynamic Overlays & 3D', badge: 'First-Person 3D', summary: 'Procedural DFS 3D labyrinth with wall-following autopilot & textured GS walls.' },
  '20_ps2_starfield_odyssey': { title: '20 · PS2 Starfield Odyssey', tier: 'Dynamic Overlays & 3D', badge: 'Additive GS Trails', summary: 'Deep-space warp starfield with procedural planets and additive GS ribbon trails.' },
  '21_win95_mystify': { title: '21 · Classic Mystify Polygons', tier: 'Dynamic Overlays & 3D', badge: 'Ring History', summary: 'Ring-buffered bouncing polygon ribbons with smooth HSV color cycling on GS.' },
  '22_win95_3d_flowerbox': { title: '22 · Classic 3D Morphing FlowerBox', tier: 'Dynamic Overlays & 3D', badge: '3D Morphing', summary: 'Continuous cube-to-blooming-octahedron 3D vertex morphing with face-normal lighting.' },
  '23_gl_3d_blend_alchemy': { title: '23 · GL 3D Hardware Blend Alchemy', tier: 'Dynamic Overlays & 3D', badge: 'GS ALPHA_1 + ZBUF', summary: 'Hardware GS ALPHA_1 blend equations (Alpha, Additive, Subtractive) & Z-masking.' },
  '24_gl_3d_color_space_volume': { title: '24 · GL 3D Color-Space Volume', tier: 'Dynamic Overlays & 3D', badge: '3D Gouraud Sort', summary: 'Volumetric 3D RGB/HSV color lattice with per-vertex Gouraud shading & depth sort.' },
  '25_gl_3d_crystal_cathedral': { title: '25 · GL 3D Crystal Cathedral', tier: 'Dynamic Overlays & 3D', badge: 'Multi-Pass Glass', summary: 'Multi-pass stained-glass 3D cathedral showcasing translucent + additive GS compositing.' },
  '26_splitscreen_fps_arena': { title: '26 · Split-Screen 4P FPS Arena', tier: 'Games & Subsystems', badge: '4P Split + Procs', summary: 'Hardware GS scissored 1P/2P/3P/4P split-screen FPS arena with callback Procs & AI bots.' },
  '27_chronometer_clock_suite': { title: '27 · PS2 Chronometer & Horology Suite', tier: 'Hardware & UI Tools', badge: 'Mechacon RTC + 6 Modes', summary: 'Live PS2 Mechacon system-time clock with Wall, VFD Digital, Polar, BCD Binary, 3D Sundial & Word/Flip modes.' },
  '28_hardware_3d_fog_showcase': { title: '28 · Hardware 3D Fog Observatory', tier: 'Games & Subsystems', badge: '6-Mode GS FOG', summary: 'Hardware GS FOGCOL + per-vertex FOG across Planar-Z, Radial 3D, Exp, Exp2, World-Y Mist/Canopy & Layered modes.' },
  '29_ps2_realtime_raytracer': { title: '29 · Bare-Metal PS2 Raytracer', tier: 'Dynamic Overlays & 3D', badge: 'R5900 Raytracer', summary: 'Real-time R5900 FPU raytracing with Fresnel glass refraction, 3-bounce mirrors, shadows & 2x temporal checkerboard.' },
  '30_realtime_and_baked_lighting_lab': { title: '30 · 64-Light Real-Time & Baked Lab', tier: 'Games & Subsystems', badge: '64 Lights + Bake', summary: 'Up to 64 simultaneous colored lights (Point/Spot/Dir) across Real-Time, 0us Baked Cast-Shadow, Hybrid & Cel-Toon modes.' },
  '31_box3d_rigid_body_physics': { title: '31 · Box3D C17 3D Rigid-Body Physics', tier: 'Games & Subsystems', badge: 'Box3D C-ABI Shard', summary: 'Imports sol-vin/box3d-cr (55 C17 TUs compiled in-process via Clang 24 R5900) for 3D rigid bodies, hulls, raycasting & explosions.' },
};

const OVERLAY_SIBLING_FOLDERS = [
  '15_verlet_windmill_chamber',
  '16_3d_verlet_cloth_and_spheres',
  '17_vu0_particle_nova',
  '18_win95_3d_pipes',
  '19_win95_3d_maze',
  '20_ps2_starfield_odyssey',
  '21_win95_mystify',
  '22_win95_3d_flowerbox',
  '23_gl_3d_blend_alchemy',
  '24_gl_3d_color_space_volume',
  '25_gl_3d_crystal_cathedral',
];

const stagedByHash = new Map();

function stageBinaryAsset(absPath) {
  const realAbs = path.resolve(absPath);
  if (!realAbs.startsWith(repoRoot)) {
    throw new Error(`Refusing to stage file outside Z:\\citrine: ${realAbs}`);
  }
  const buf = fs.readFileSync(realAbs);
  if (buf.length < 256 && buf.toString('utf8', 0, Math.min(40, buf.length)).startsWith('version https://git-lfs.github.com/spec/')) {
    throw new Error(`Git LFS pointer detected instead of binary content for ${realAbs} (run 'git lfs pull')`);
  }
  const sha = crypto.createHash('sha256').update(buf).digest('hex').slice(0, 16);
  const ext = path.extname(realAbs).toLowerCase();
  const safeBase = path.basename(realAbs, ext).replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 40);
  const mediaFile = `${safeBase}_${sha}${ext}`;
  if (!stagedByHash.has(mediaFile)) {
    fs.writeFileSync(path.join(mediaOutDir, mediaFile), buf);
    stagedByHash.set(mediaFile, buf.length);
  }
  return {
    url: `./media/${mediaFile}`,
    size: buf.length,
    sha256_16: sha,
  };
}

function walkExampleFiles(exDir) {
  const out = [];
  function rec(cur) {
    const relDir = path.relative(exDir, cur).replace(/\\/g, '/');
    const inShardLib = relDir === 'lib' || relDir.startsWith('lib/');
    for (const ent of fs.readdirSync(cur, { withFileTypes: true })) {
      if (ent.name === '.citrine' || ent.name.startsWith('.')) continue;
      if (inShardLib && ent.isDirectory() && (ent.name === 'spec' || ent.name === 'scripts' || ent.name === 'rsrc')) {
        continue;
      }
      const full = path.join(cur, ent.name);
      if (ent.isDirectory()) {
        rec(full);
      } else if (ent.isFile()) {
        const ext = path.extname(ent.name).toLowerCase();
        if (SKIP_EXTS.has(ext)) continue;
        out.push(full);
      }
    }
  }
  rec(exDir);
  return out.sort();
}

function sanitizeSourcePaths(content) {
  return content
    .replace(/F:[\\/]+Game Dev[^\r\n"`']*/gi, 'assets/cc0_library')
    .replace(/C:[\\/]+(?:Windows|Users)[^\r\n"`']*/gi, 'assets/fonts');
}

const catalogExamples = [];

function processCategory(category, subDirName, metaTable) {
  const catDir = path.join(repoRoot, 'examples', subDirName);
  const folders = fs.readdirSync(catDir, { withFileTypes: true })
    .filter((d) => d.isDirectory() && /^\d+_/.test(d.name))
    .map((d) => d.name)
    .sort();

  for (const folder of folders) {
    const id = `${category}/${folder}`;
    const exRoot = path.join(catDir, folder);
    const allFiles = walkExampleFiles(exRoot);
    const meta = metaTable[folder] || { title: folder, tier: category === 'basic' ? 'Basic' : 'Advanced', badge: 'Crystal', summary: '' };

    const textFiles = {};
    const binaryAssets = [];
    const optionalAssets = [];
    const usesMacroTools = allFiles.some((f) => path.relative(exRoot, f).replace(/\\/g, '/').startsWith('tools/'));

    for (const absFile of allFiles) {
      const rel = path.relative(exRoot, absFile).replace(/\\/g, '/');
      const ext = path.extname(absFile).toLowerCase();

      // Lean default filter for heavy media viewer examples so browser ISO builds stay fast & compact
      let isOptionalExtra = false;
      if (id === 'advanced/01_optical_music_player' && rel.startsWith('album/') && ext === '.ogg') {
        const isTrack1Or2 = / - 01 | - 02 /.test(rel);
        if (!isTrack1Or2) isOptionalExtra = true;
      } else if (id === 'advanced/03_multi_format_model_viewer' && rel.startsWith('models_src/') && ext !== '.txt') {
        const keepLean = rel === 'models_src/glb/windmill.glb' || rel.startsWith('models_src/gltf/');
        if (!keepLean) isOptionalExtra = true;
      } else if (id === 'advanced/04_pan_unicode_font_explorer' && rel.startsWith('fonts_src/') && ext !== '.txt') {
        const keepLean = rel.startsWith('fonts_src/monogram') ||
                         rel.startsWith('fonts_src/citrine_arcade') ||
                         rel.startsWith('fonts_src/citrine_term');
        if (!keepLean) isOptionalExtra = true;
      } else if (id === 'advanced/09_open_world_zone_streaming' && rel.startsWith('assets/original/')) {
        isOptionalExtra = true;
      }

      if (TEXT_EXTS.has(ext)) {
        let content = fs.readFileSync(absFile, 'utf8');
        if (id === 'advanced/02_dvd_cinema_video_player' && rel === 'main.cr') {
          content = content.replace(
            '../09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm',
            'videos_src/tv_reflection.webm'
          );
        } else if (id === 'advanced/03_multi_format_model_viewer' && rel === 'main.cr') {
          content = content
            .split('\n')
            .filter((ln) => !ln.startsWith('add_model ') || ln.includes('windmill.glb') || ln.includes('chest_gold.gltf'))
            .join('\n');
        } else if (id === 'advanced/04_pan_unicode_font_explorer' && rel === 'main.cr') {
          content = content
            .replace(/\.\.\/01_optical_music_player\/assets\/fonts\//g, 'assets/fonts/')
            .split('\n')
            .filter((ln) => {
              if (!ln.startsWith('add_font ')) return true;
              return ln.includes('monogram-bitfontmaker.json') ||
                     ln.includes('citrine_arcade_7px.fnt') ||
                     ln.includes('m3x6.ttf');
            })
            .join('\n');
        } else if (id === 'advanced/14_dynamic_overlay_screensaver_menu' && rel === 'main.cr') {
          for (const ovlFolder of OVERLAY_SIBLING_FOLDERS) {
            content = content.replace(
              `../${ovlFolder}/overlay.cr`,
              `./overlays/${ovlFolder}/overlay.cr`
            );
          }
        }
        textFiles[rel] = sanitizeSourcePaths(content);
      } else {
        const staged = stageBinaryAsset(absFile);
        const entry = { path: rel, url: staged.url, size: staged.size, sha: staged.sha256_16 };
        if (isOptionalExtra) {
          optionalAssets.push(entry);
        } else {
          binaryAssets.push(entry);
        }
      }
    }

    // Self-contained workspace assets for viewer examples (`02`, `03`, `04`)
    const sharedUiFonts = ['m3x6.ttf', 'm6x11.ttf', 'BoutiqueBitmap9x9.ttf', 'VonwaonBitmap-16px.ttf'];
    if (
      id === 'advanced/02_dvd_cinema_video_player' ||
      id === 'advanced/03_multi_format_model_viewer' ||
      id === 'advanced/04_pan_unicode_font_explorer'
    ) {
      for (const fn of sharedUiFonts) {
        const fAbs = path.join(repoRoot, 'examples', 'advanced', '01_optical_music_player', 'assets', 'fonts', fn);
        if (fs.existsSync(fAbs)) {
          const staged = stageBinaryAsset(fAbs);
          binaryAssets.push({ path: `assets/fonts/${fn}`, url: staged.url, size: staged.size, sha: staged.sha256_16 });
        }
      }
    }
    if (id === 'advanced/02_dvd_cinema_video_player') {
      const vidAbs = path.join(
        repoRoot,
        'examples',
        'advanced',
        '09_open_world_zone_streaming',
        'assets',
        'original',
        'Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm'
      );
      const staged = stageBinaryAsset(vidAbs);
      binaryAssets.push({ path: 'videos_src/tv_reflection.webm', url: staged.url, size: staged.size, sha: staged.sha256_16 });
    }

    // Self-contained `COV1` overlay sources for `advanced/14_dynamic_overlay_screensaver_menu`
    if (id === 'advanced/14_dynamic_overlay_screensaver_menu') {
      for (const ovlFolder of OVERLAY_SIBLING_FOLDERS) {
        const ovlRoot = path.join(repoRoot, 'examples', 'advanced', ovlFolder);
        for (const ovlAbs of walkExampleFiles(ovlRoot)) {
          const ovlRel = path.relative(ovlRoot, ovlAbs).replace(/\\/g, '/');
          if (ovlRel === 'main.cr') continue; // Overlay build uses `overlay.cr` + `src/**`
          const ovlExt = path.extname(ovlAbs).toLowerCase();
          if (TEXT_EXTS.has(ovlExt)) {
            textFiles[`overlays/${ovlFolder}/${ovlRel}`] = sanitizeSourcePaths(fs.readFileSync(ovlAbs, 'utf8'));
          }
        }
      }
    }

    const fileKeys = Object.keys(textFiles);
    const hasCpp = fileKeys.some((k) => /\.(?:cc|cpp|cxx|hh|hpp|hxx)$/i.test(k));
    const hasC = !hasCpp && fileKeys.some((k) => /\.(?:c|h)$/i.test(k));

    catalogExamples.push({
      id,
      slug: folder,
      category,
      title: meta.title,
      tier: meta.tier,
      badge: meta.badge || meta.tier,
      summary: meta.summary,
      entry: 'main.cr',
      usesMacroTools,
      hasC,
      hasCpp,
      files: textFiles,
      binaryAssets,
      optionalAssets,
    });
  }
}

processCategory('basic', 'basic', BASIC_META);
processCategory('advanced', 'advanced', ADVANCED_META);

// Stage CC0-1.0 Starter Asset Library (`assets/cc0_library/manifest.json`)
const cc0ManifestPath = path.join(repoRoot, 'assets', 'cc0_library', 'manifest.json');
const cc0Raw = JSON.parse(fs.readFileSync(cc0ManifestPath, 'utf8'));
const cc0Items = cc0Raw.assets.map((item) => {
  const mainAbs = path.join(repoRoot, item.path);
  const mainStaged = stageBinaryAsset(mainAbs);
  const companions = (item.companion_paths || []).map((cp) => {
    const cAbs = path.join(repoRoot, cp);
    const cStaged = stageBinaryAsset(cAbs);
    return {
      filename: path.basename(cp),
      url: cStaged.url,
      size: cStaged.size,
    };
  });
  return {
    id: item.id,
    title: item.title,
    category: item.category,
    format: item.format,
    filename: path.basename(item.path),
    targetDir: item.target_dir,
    url: mainStaged.url,
    sizeBytes: item.size_bytes,
    companions,
    author: item.author,
    pack: item.pack,
    sourceUrl: item.source_url,
    license: item.license,
    snippet: item.snippet,
  };
});

const outJsPath = path.join(jsOutDir, 'examples_catalog.generated.js');
const jsSource = `// Auto-generated by scripts/generate_web_catalog.mjs — DO NOT EDIT MANUALLY
export const CITRINE_EXAMPLES = ${JSON.stringify(catalogExamples, null, 2)};

export const CITRINE_CC0_LIBRARY = ${JSON.stringify(cc0Items, null, 2)};
`;
fs.writeFileSync(outJsPath, jsSource, 'utf8');

let totalStagedBytes = 0;
for (const sz of stagedByHash.values()) totalStagedBytes += sz;
const basicCount = catalogExamples.filter((e) => e.category === 'basic').length;
const advCount = catalogExamples.filter((e) => e.category === 'advanced').length;
console.log(
  `[CitrineWebCatalog] Generated ${catalogExamples.length} examples (${basicCount} basic + ${advCount} advanced) & ` +
  `${cc0Items.length} CC0 starter assets (${stagedByHash.size} deduplicated lazy media files = ${(totalStagedBytes / (1024 * 1024)).toFixed(2)} MB).`
);
