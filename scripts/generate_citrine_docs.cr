# =============================================================================
# Citrine Web Studio — Build-Time Citrine SDK Guides & API Reference Bundler
# =============================================================================
# Compiles Citrine's complete documentation into `web/js/citrine_docs_catalog.generated.js`:
#   1. All 19 Jasper Learning-Track Guides (`docs_src/**/*.yml`)
#   2. All Developer Guides (`docs/guides/*.md`, `docs/BYTECODE_SPEC.md`, `CREDITS.md`)
#   3. Complete PlayStation 2 Game API Reference (`src/stubs/**/*.cr`) +
#      Compile-Time Asset Tools API (`src/citrine/tools/*.cr`) via `Citrine::DocExtractor`!
# =============================================================================

require "json"
require "yaml"
require "../src/citrine/version"
require "../src/citrine/web/doc_extractor"

repo_root = File.expand_path("..", __DIR__)
out_web_dir = ARGV[0]? ? File.expand_path(ARGV[0]) : File.join(repo_root, "web")
out_js_dir = File.join(out_web_dir, "js")
Dir.mkdir_p(out_js_dir)

struct SdkGuideEntry
  include JSON::Serializable

  property id : String
  property title : String
  property track : String
  property summary : String
  property related_sources : Array(String)
  property markdown : String

  def initialize(
    @id : String,
    @title : String,
    @track : String,
    @summary : String,
    @related_sources : Array(String),
    @markdown : String,
  )
  end
end

TRACK_LABELS = {
  "01_getting_started"     => "01 · Getting Started",
  "02_ps2_hardware"        => "02 · PS2 Hardware (EE/GS/SPU2)",
  "03_virtual_machine"     => "03 · Citrine-32 VM & Memory",
  "04_raylib_api"          => "04 · 2D/3D Graphics & Input API",
  "05_asset_pipeline"      => "05 · Asset Pipeline & ISO Mastering",
  "06_debugging"           => "06 · Debugging & PCSX2 Telemetry",
  "07_concurrency"         => "07 · Fibers & CSP Concurrency",
  "08_media_pipeline"      => "08 · Embedded FFmpeg Media",
  "09_testing_suite"       => "09 · PS2 Hardware Spec Suite",
  "10_metaprogramming"     => "10 · Macros & Compile-Time ECS",
  "11_modular_subsystems"  => "11 · Modular Subsystems & DSL",
  "12_advanced_subsystems" => "12 · Overlays, VFS, Physics & Shaders",
  "13_deep_guides"         => "13 · Architecture & Deep Guides",
}

guides = [] of SdkGuideEntry

# 1. Built-in Web Studio & `citrine editor` Quickstart Guide
guides << SdkGuideEntry.new(
  id: "WEB_STUDIO_AND_EDITOR_CLI",
  title: "Citrine Web Studio & Local Editor CLI",
  track: "01 · Getting Started",
  summary: "Using Citrine Web Studio in the browser or launching locally via `citrine editor`.",
  related_sources: ["src/citrine/cli/editor_command.cr", "web/index.html"],
  markdown: <<-MD
# Citrine Web Studio & `citrine editor`

Citrine includes a **100% client-side PlayStation 2 WebAssembly IDE, Visual Asset Workbench, MIPS R5900 / GS GIFtag Hardware Inspector, Live Game Docs Viewer, and Streaming `.ISO` Studio**.

## Launching Locally with `citrine editor`

Run `citrine editor` from any terminal to start a local Cross-Origin Isolated (`COOP`/`COEP`) studio server and open your browser automatically:

```bash
# Launch Citrine Web Studio on http://127.0.0.1:7900
citrine editor

# Open a specific PlayStation 2 game folder directly in the Web Studio
citrine editor ./my_ps2_game --port 7900

# Headless server mode (do not auto-launch OS browser)
citrine editor --port 8080 --no-open
```

When launched against a local game directory (`citrine editor ./my_ps2_game`), the Web Studio automatically mounts your local `.cr` sources, Markdown docs, and binary assets, and generates live **Current Game Docs** right inside the **`[ DOCS ]`** tab.

## Keyboard Shortcuts

- `Ctrl+Enter` (`Cmd+Enter`): Compile `.cr` → `.cbc` → MIPS R5900 `BOOT.ELF` & open Hardware Inspector
- `Ctrl+Shift+B` (`Cmd+Shift+B`): Build & export bootable PlayStation 2 `.ISO` disc (zero-RAM-copy OPFS stream)
- `Ctrl+Shift+F` (`Cmd+Shift+F`): Format active Crystal source file
MD
)

# 2. Parse all 19 Jasper `docs_src/**/*.yml` Learning-Track Guides
docs_src_dir = File.join(repo_root, "docs_src")
if Dir.exists?(docs_src_dir)
  yml_files = Dir.glob(docs_src_dir.gsub('\\', '/') + "/**/*.yml").sort!
  yml_files.each do |yf|
    doc = YAML.parse(File.read(yf))
    gid = doc["id"]?.try(&.as_s?) || File.basename(yf, ".yml").upcase
    title = doc["title"]?.try(&.as_s?) || gid
    summary = doc["summary"]?.try(&.as_s?) || ""
    raw_track = doc["track"]?.try(&.as_s?) || File.basename(File.dirname(yf))
    track = TRACK_LABELS[raw_track]? || raw_track
    overview = doc["overview"]?.try(&.as_s?) || ""
    rel_srcs = doc["related_sources"]?.try(&.as_a?.try(&.compact_map(&.as_s?))) || [] of String

    md = String.build do |io|
      io << "# " << title << "\n\n"
      unless summary.empty?
        io << "> " << summary << "\n\n"
      end
      unless overview.strip.empty?
        io << overview.strip << "\n\n"
      end
      if secs = doc["sections"]?.try(&.as_a?)
        secs.each do |sec|
          stitle = sec["title"]?.try(&.as_s?) || ""
          ssum = sec["summary"]?.try(&.as_s?) || ""
          scontent = sec["content"]?.try(&.as_s?) || ""
          io << "## " << stitle << "\n\n" unless stitle.empty?
          io << "*" << ssum << "*\n\n" unless ssum.empty?
          io << scontent.strip << "\n\n" unless scontent.strip.empty?
        end
      end
      unless rel_srcs.empty?
        io << "---\n\n### Related SDK Sources\n\n"
        rel_srcs.each { |rs| io << "- `" << rs << "`\n" }
      end
    end

    guides << SdkGuideEntry.new(
      id: gid,
      title: title,
      track: track,
      summary: summary,
      related_sources: rel_srcs,
      markdown: md
    )
  end
end

# 3. Ingest Deep Markdown Guides (`docs/guides/*.md`, `docs/BYTECODE_SPEC.md`, `CREDITS.md`)
extra_md_guides = [
  {"MEMORY_AND_GC", "Memory & Garbage Collection Guide", "docs/guides/MEMORY_AND_GC.md"},
  {"OVERLAYS_AND_DISC_LAYOUT", "Overlays & Contiguous Disc Layout Guide", "docs/guides/OVERLAYS_AND_DISC_LAYOUT.md"},
  {"3D_COLLISION_AND_ASSETS", "3D Rendering, Collision & Asset Conditioning", "docs/guides/3D_COLLISION_AND_ASSETS.md"},
  {"BYTECODE_SPEC", "Citrine-32 Bytecode & ISA Specification", "docs/BYTECODE_SPEC.md"},
  {"CC0_CREDITS", "CC0-1.0 Starter Asset Library & Credits", "CREDITS.md"},
]
extra_md_guides.each do |(gid, fallback_title, rel_p)|
  abs_p = File.join(repo_root, rel_p)
  next unless File.file?(abs_p)
  content = File.read(abs_p)
  sum = Citrine::DocExtractor.first_summary_line(content)
  guides << SdkGuideEntry.new(
    id: gid,
    title: fallback_title,
    track: TRACK_LABELS["13_deep_guides"],
    summary: sum,
    related_sources: [rel_p],
    markdown: content
  )
end

# 4. Extract Complete Citrine Game API (`src/stubs/**/*.cr`) & Asset Tools API (`src/citrine/tools/*.cr`)
stubs_dir = File.join(repo_root, "src", "stubs")
stubs_bundle = Citrine::DocExtractor.extract_project(
  stubs_dir,
  project_name: "Citrine PlayStation 2 Game API",
  entry_rel: "citrine.cr",
  require_mapper: ->(rel : String) {
    if rel == "citrine.cr"
      "citrine"
    else
      rel.sub(/\.cr\z/, "")
    end
  }
)

tools_dir = File.join(repo_root, "src", "citrine", "tools")
tools_bundle = Citrine::DocExtractor.extract_project(
  tools_dir,
  project_name: "Citrine Compile-Time Asset Tools",
  entry_rel: "context.cr",
  require_mapper: ->(_rel : String) { "citrine/tools" }
)

all_raw_types = stubs_bundle.types + tools_bundle.types

# Consolidate all top-level (`kind == "script"`) functions, macros, constants, and top-level
# aliases + built-in Crystal/PS2 runtime primitives into a single unified `Top Level` entry
# placed at the very top (index 0) of `CITRINE_SDK_TYPES`.
top_level = Citrine::DocExtractor::TypeDoc.new("Top Level", "Top Level", "toplevel")
top_level.require_path = "citrine"
top_level.file = "citrine.cr"
top_level.line = 1
top_level.summary = "Global top-level functions, macros, constants, aliases, and runtime builtins available directly at file scope."
top_level.doc = <<-MD
Global methods, macros, module shortcuts, and runtime primitives available at the **top level** of any Citrine PlayStation 2 program without a module receiver.

```crystal
require "citrine"

# Top-level terminal I/O, cooperative fibers, and declarative asset baking
puts "Booting Emotion Engine..."
sfx_path = bake_spu2_sound("assets/laser.wav")

spawn do
  puts "Background fiber running!"
end
```
MD

builtin_top_methods = [
  Citrine::DocExtractor::MethodDoc.new(
    name: "puts",
    signature: "puts(*objects) : Nil",
    return_type: "Nil",
    kind: "toplevel",
    doc: "Prints each argument followed by a newline directly to the PlayStation 2 Emotion Engine SIO / SIF debug output terminal.",
    summary: "Prints formatted lines to the PlayStation 2 EE debug terminal.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "print",
    signature: "print(*objects) : Nil",
    return_type: "Nil",
    kind: "toplevel",
    doc: "Writes each argument without a trailing newline to the PlayStation 2 Emotion Engine debug output terminal.",
    summary: "Writes values without a trailing newline to the EE debug terminal.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "p",
    signature: "p(object)",
    return_type: "",
    kind: "toplevel",
    doc: "Prints an inspected representation of `object` to the EE debug terminal and returns `object` unchanged.",
    summary: "Inspects an expression to the EE debug terminal and returns it.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "spawn",
    signature: "spawn(&block : -> Nil) : Fiber",
    return_type: "Fiber",
    kind: "toplevel",
    doc: "Spawns a lightweight cooperative coroutine scheduled on Citrine's zero-OS Emotion Engine Fiber ring. Pair with `Fiber.yield`, `sleep`, or `Channel(T)`.",
    summary: "Spawns a cooperative coroutine Fiber on the Emotion Engine.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "sleep",
    signature: "sleep(seconds : Number) : Nil",
    return_type: "Nil",
    kind: "toplevel",
    doc: "Suspends the active cooperative `Fiber` for `seconds` using hardware frame-accurate timing while allowing sibling fibers to execute.",
    summary: "Yields the active cooperative Fiber for `seconds`.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "loop",
    signature: "loop(&block : ->) : Nil",
    return_type: "Nil",
    kind: "toplevel",
    doc: "Executes `&block` repeatedly until terminated explicitly with `break`, `return`, or `exit`.",
    summary: "Runs an unbounded loop until broken with `break` or `exit`.",
    file: "citrine.cr",
    line: 1
  ),
  Citrine::DocExtractor::MethodDoc.new(
    name: "raise",
    signature: "raise(message_or_exception : String | Exception) : NoReturn",
    return_type: "NoReturn",
    kind: "toplevel",
    doc: "Throws an exception up the active `begin` / `rescue` / `ensure` unwind table, or triggers the hardware GS diagnostic crash screen if uncaught.",
    summary: "Raises an exception across the active `rescue` / `ensure` unwind stack.",
    file: "citrine.cr",
    line: 1
  ),
]

seen_method_sigs = Set(String).new
builtin_top_methods.each do |bm|
  seen_method_sigs << bm.signature
  top_level.instance_methods << bm
end

seen_macro_sigs = Set(String).new
seen_const_names = Set(String).new

all_raw_types.select { |t| t.kind == "script" }.each do |st|
  req_note = (!st.require_path.empty? && st.require_path != "citrine") ? " *(requires `\"#{st.require_path}\"`)*" : ""

  st.constants.each do |c|
    next if seen_const_names.includes?(c.name)
    seen_const_names << c.name
    cdoc = c.doc.empty? ? "Top-level shortcut constant#{req_note}." : "#{c.doc}#{req_note}"
    top_level.constants << Citrine::DocExtractor::ConstantDoc.new(c.name, c.value, cdoc, c.file, c.line)
  end

  (st.class_methods + st.instance_methods).each do |m|
    clean_sig = m.signature.sub(/\Aself\./, "")
    next if seen_method_sigs.includes?(clean_sig)
    seen_method_sigs << clean_sig
    mdoc = req_note.empty? ? m.doc : (m.doc.empty? ? "Requires `\"#{st.require_path}\"`." : "#{m.doc}\n\n*Requires `\"#{st.require_path}\"`.*")
    top_level.instance_methods << Citrine::DocExtractor::MethodDoc.new(
      name: m.name,
      signature: clean_sig,
      return_type: m.return_type,
      kind: "toplevel",
      doc: mdoc,
      summary: m.summary,
      file: m.file,
      line: m.line
    )
  end

  st.macros.each do |mac|
    next if seen_macro_sigs.includes?(mac.signature)
    seen_macro_sigs << mac.signature
    mdoc = req_note.empty? ? mac.doc : (mac.doc.empty? ? "Requires `\"#{st.require_path}\"`." : "#{mac.doc}\n\n*Requires `\"#{st.require_path}\"`.*")
    top_level.macros << Citrine::DocExtractor::MethodDoc.new(
      name: mac.name,
      signature: mac.signature,
      return_type: mac.return_type,
      kind: "macro",
      doc: mdoc,
      summary: mac.summary,
      file: mac.file,
      line: mac.line
    )
  end
end

# Also surface top-level type aliases (`Rectangle`, `Port`, `PadButton`, `Sound`, etc.) inside `Top Level` constants/aliases
all_raw_types.select { |t| t.kind == "alias" && !t.full_name.includes?("::") }.sort_by(&.full_name).each do |al|
  next if seen_const_names.includes?(al.full_name)
  seen_const_names << al.full_name
  req_note = (!al.require_path.empty? && al.require_path != "citrine") ? " (requires `#{al.require_path}`)" : ""
  al_doc = al.doc.empty? ? "Top-level type alias#{req_note}." : "#{Citrine::DocExtractor.first_summary_line(al.doc)}#{req_note}"
  top_level.constants << Citrine::DocExtractor::ConstantDoc.new(al.full_name, al.superclass, al_doc, al.file, al.line)
end

top_level.constants.sort_by!(&.name)

named_sdk_types = all_raw_types
  .reject { |t| t.kind == "script" }
  .sort_by!(&.full_name)

all_sdk_types = [top_level] + named_sdk_types

out_file = File.join(out_js_dir, "citrine_docs_catalog.generated.js")
File.open(out_file, "w") do |f|
  f.puts "// Auto-generated by scripts/generate_citrine_docs.cr — DO NOT EDIT MANUALLY"
  f.puts "export const CITRINE_SDK_VERSION = #{Citrine::VERSION.to_json};"
  f.puts "export const CITRINE_SDK_GUIDES = #{guides.to_pretty_json};"
  f.puts "export const CITRINE_SDK_TYPES = #{all_sdk_types.to_pretty_json};"
end

puts "[CitrineDocsCatalog] Generated #{guides.size} SDK guides & #{all_sdk_types.size} documented Citrine PS2 API types -> #{out_file} (#{(File.size(out_file) / 1024.0).round(1)} KB)"
