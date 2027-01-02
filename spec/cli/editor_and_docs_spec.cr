require "spec"
require "http/client"
require "json"
require "file_utils"
require "../../src/citrine/web/doc_extractor"

private def make_temp_editor_project : String
  dir = File.join(Dir.tempdir, "citrine_editor_spec_#{Process.pid}_#{Random.rand(100_000)}")
  FileUtils.mkdir_p(File.join(dir, "src"))
  FileUtils.mkdir_p(File.join(dir, "assets"))

  File.write(File.join(dir, "README.md"), <<-MD)
  # Starblade Arena PS2

  High-speed 60 FPS arena combat built on Citrine for PlayStation 2.
  MD

  File.write(File.join(dir, "main.cr"), <<-CR)
  # Starblade Arena — DualShock 2 Arcade Action
  # Controls: Left Stick to steer, Cross to boost, Square to fire plasma.
  require "citrine"
  require "citrine/draw3d"
  require "./src/fighter"

  Citrine.init_window(640, 448, "Starblade Arena PS2")
  Citrine.set_target_fps(60)

  sfx = Citrine::Audio.load_sound("assets/beep.vag")
  ship = Arena::StarFighter.new("Vanguard-01")

  while Citrine.window_open?
    Citrine.begin_drawing
    ship.tick(0.016_f32)
    Citrine.end_drawing
  end
  Citrine.close_window
  CR

  File.write(File.join(dir, "src", "fighter.cr"), <<-CR)
  module Arena
    # Weapon firing mode selectable via R1/L1 triggers.
    enum WeaponMode
      Spread
      Laser
    end

    # Compact telemetry packet recorded per sector.
    record SectorStat, kills : Int32, accuracy : Float32

    # Player-controlled PlayStation 2 starfighter entity.
    class StarFighter
      MAX_SHIELD = 250

      # Pilot callsign rendered above the HUD reticle.
      property callsign : String

      # Remaining shield energy points.
      getter shield : Int32 = MAX_SHIELD

      # Active weapon firing mode.
      property mode : WeaponMode = WeaponMode::Spread

      # Spawns a new fighter with full shields.
      def initialize(@callsign : String)
      end

      # Advances ship physics and cooldown timers by `dt` seconds.
      def tick(dt : Float32) : Nil
      end
    end
  end
  CR

  # Synthetic 48-byte VAGp header + 1 block
  vag_bytes = Bytes.new(64, 0_u8)
  "VAGp".to_slice.copy_to(vag_bytes)
  File.write(File.join(dir, "assets", "beep.vag"), vag_bytes)

  dir
end

describe "Citrine::DocExtractor & `citrine editor` Local Web Studio Server" do
  it "extracts live game metadata, Markdown docs, types, properties, enums, records, and methods" do
    proj_dir = make_temp_editor_project
    begin
      bundle = Citrine::DocExtractor.extract_project(
        project_dir: proj_dir,
        project_name: "Starblade Arena",
        entry_rel: "main.cr"
      )

      bundle.ok.should be_true
      bundle.warnings.should be_empty
      bundle.overview_markdown.should contain("DualShock 2 Arcade Action")

      gm = bundle.game_meta
      gm.window_width.should eq(640)
      gm.window_height.should eq(448)
      gm.window_title.should eq("Starblade Arena PS2")
      gm.target_fps.should eq(60)
      gm.requires.should contain("citrine")
      gm.requires.should contain("citrine/draw3d")
      gm.referenced_assets.should contain("assets/beep.vag")
      gm.source_files_count.should eq(2)

      bundle.pages.any? { |p| p.file == "README.md" && p.title == "Starblade Arena PS2" }.should be_true

      type_names = bundle.types.map(&.full_name)
      type_names.should contain("Arena")
      type_names.should contain("Arena::WeaponMode")
      type_names.should contain("Arena::SectorStat")
      type_names.should contain("Arena::StarFighter")

      fighter = bundle.types.find { |t| t.full_name == "Arena::StarFighter" }.not_nil!
      fighter.kind.should eq("class")
      fighter.file.should eq("src/fighter.cr")
      fighter.doc.should contain("Player-controlled PlayStation 2 starfighter")
      fighter.constants.any? { |c| c.name == "MAX_SHIELD" && c.value == "250" }.should be_true
      fighter.properties.any? { |p| p.name == "callsign" && p.type_name == "String" }.should be_true
      fighter.properties.any? { |p| p.name == "shield" && p.access == "getter" }.should be_true
      fighter.constructors.any? { |m| m.name == "new" }.should be_true
      fighter.instance_methods.any? { |m| m.name == "tick" && m.return_type == "Nil" }.should be_true
    ensure
      FileUtils.rm_rf(proj_dir)
    end
  end

  it "places `Top Level` at the top of the generated Citrine PS2 API docs catalog with top-level methods, macros, and aliases" do
    repo_root = File.expand_path("../..", __DIR__)
    cat_path = File.join(repo_root, "web", "js", "citrine_docs_catalog.generated.js")
    if File.exists?(cat_path)
      cat_js = File.read(cat_path)
      marker = "export const CITRINE_SDK_TYPES = "
      idx = cat_js.index(marker).not_nil!
      json_body = cat_js[(idx + marker.size)..].strip.rstrip(';')
      arr = JSON.parse(json_body).as_a
      arr.should_not be_empty
      top = arr[0]
      top["full_name"].as_s.should eq("Top Level")
      top["kind"].as_s.should eq("toplevel")
      top_methods = top["instance_methods"].as_a.map { |m| m["name"].as_s }
      top_methods.should contain("puts")
      top_methods.should contain("spawn")
      top_methods.should contain("bake_texture")
      top_methods.should contain("draw_model")
      top_methods.should contain("disc_layout")
      top_methods.should contain("asm")
      top_macros = top["macros"].as_a.map { |m| m["name"].as_s }
      top_macros.should contain("context")
      top_macros.should contain("input_map")
      top_consts = top["constants"].as_a.map { |c| c["name"].as_s }
      top_consts.should contain("Draw3D")
      top_consts.should contain("Rectangle")
    end
  end

  it "gracefully reports syntax warnings while still extracting docs from valid game files" do
    proj_dir = make_temp_editor_project
    begin
      File.write(File.join(proj_dir, "src", "broken.cr"), "class HalfTyped\n  def oops(\n")
      bundle = Citrine::DocExtractor.extract_project(proj_dir, "Starblade", "main.cr")
      bundle.ok.should be_true
      bundle.warnings.size.should eq(1)
      bundle.warnings.first.file.should eq("src/broken.cr")
      bundle.types.any? { |t| t.full_name == "Arena::StarFighter" }.should be_true
    ensure
      FileUtils.rm_rf(proj_dir)
    end
  end

  it "serves Cross-Origin Isolated Web Studio, Docs catalog, and safe local project endpoints via `citrine editor`" do
    repo_root = File.expand_path("../..", __DIR__)
    citrine_bin = {% if flag?(:win32) %}
                    File.join(repo_root, "bin", "citrine.exe")
                  {% else %}
                    File.join(repo_root, "bin", "citrine")
                  {% end %}
    File.exists?(citrine_bin).should be_true

    proj_dir = make_temp_editor_project
    out_r, out_w = IO.pipe
    err_r, err_w = IO.pipe

    proc = Process.new(
      citrine_bin,
      ["editor", proj_dir, "--port", "0", "--no-open"],
      chdir: repo_root,
      output: out_w,
      error: err_w
    )
    out_w.close
    err_w.close

    begin
      bound_port : Int32? = nil
      banner_lines = [] of String
      out_r.each_line do |line|
        banner_lines << line
        if m = /URL:\s+http:\/\/127\.0\.0\.1:(\d+)\//.match(line)
          bound_port = m[1].to_i
        end
        break if line.includes?("Press Ctrl+C")
      end

      port = bound_port.not_nil!
      port.should be > 0

      HTTP::Client.new("127.0.0.1", port) do |client|
        client.read_timeout = 10.seconds

        # 1. Root index.html + COOP / COEP Cross-Origin Isolation headers
        res_html = client.get("/")
        res_html.status_code.should eq(200)
        res_html.headers["Cross-Origin-Opener-Policy"]?.should eq("same-origin")
        res_html.headers["Cross-Origin-Embedder-Policy"]?.should eq("require-corp")
        res_html.headers["Cross-Origin-Resource-Policy"]?.should eq("same-origin")
        res_html.body.should contain("CITRINE STUDIO")
        res_html.body.should contain("data-panel=\"docs\"")

        # 2. Docs Viewer frontend module + (when built) SDK Docs catalog & Studio WebAssembly gzip binary
        res_viewer = client.get("/js/docs_viewer.js")
        res_viewer.status_code.should eq(200)
        res_viewer.body.should contain("DocsViewerController")

        has_docs_cat = File.exists?(File.join(repo_root, "dist", "studio", "js", "citrine_docs_catalog.generated.js")) ||
                       File.exists?(File.join(repo_root, "web", "js", "citrine_docs_catalog.generated.js"))
        if has_docs_cat
          res_docs = client.get("/js/citrine_docs_catalog.generated.js")
          res_docs.status_code.should eq(200)
          res_docs.body.should contain("CITRINE_SDK_GUIDES")
          res_docs.body.should contain("CITRINE_SDK_TYPES")
        end

        has_wasm_gz = File.exists?(File.join(repo_root, "dist", "studio", "wasm", "citrine_studio.wasm.gz")) ||
                      File.exists?(File.join(repo_root, "web", "wasm", "citrine_studio.wasm.gz"))
        if has_wasm_gz
          res_wasm = client.get("/wasm/citrine_studio.wasm.gz")
          res_wasm.status_code.should eq(200)
          res_wasm.headers["Content-Type"]?.should eq("application/gzip")
          wasm_slice = res_wasm.body.to_slice
          wasm_slice.size.should be > 100_000
          wasm_slice[0].should eq(0x1f_u8)
          wasm_slice[1].should eq(0x8b_u8)
        end

        # 3. Mounted local project manifest (`/api/local-project`)
        res_proj = client.get("/api/local-project")
        res_proj.status_code.should eq(200)
        manifest = JSON.parse(res_proj.body)
        manifest["ok"].as_bool.should be_true
        manifest["enabled"].as_bool.should be_true
        manifest["entry"].as_s.should eq("main.cr")
        manifest["textFiles"]["main.cr"].as_s.should contain("Starblade Arena PS2")
        manifest["textFiles"]["src/fighter.cr"].as_s.should contain("class StarFighter")
        manifest["binaryAssets"].as_a.any? { |b| b["path"].as_s == "assets/beep.vag" && b["size"].as_i64 == 64 }.should be_true

        # 4. Binary asset streaming & path-traversal rejection
        res_bin = client.get("/api/local-project/file?path=assets/beep.vag")
        res_bin.status_code.should eq(200)
        res_bin.body.to_slice.size.should eq(64)
        String.new(res_bin.body.to_slice[0, 4]).should eq("VAGp")

        res_trav1 = client.get("/api/local-project/file?path=../../README.md")
        res_trav1.status_code.should eq(403)

        res_trav2 = client.get("/..%2F..%2FREADME.md")
        res_trav2.status_code.should eq(403)

        # 5. Disk sync (`POST /api/local-project/save`) & traversal protection
        bad_save = client.post(
          "/api/local-project/save",
          headers: HTTP::Headers{"Content-Type" => "application/json"},
          body: {textFiles: {"../escape.cr" => "puts 1"}}.to_json
        )
        bad_save.status_code.should eq(403)

        good_save = client.post(
          "/api/local-project/save",
          headers: HTTP::Headers{"Content-Type" => "application/json"},
          body: {textFiles: {"src/notes.md" => "# Saved from Citrine Web Studio\n"}}.to_json
        )
        good_save.status_code.should eq(200)
        File.read(File.join(proj_dir, "src", "notes.md")).should contain("Saved from Citrine Web Studio")
      end
    ensure
      begin
        proc.terminate
      rescue
      end
      begin
        proc.wait
      rescue
      end
      out_r.close
      err_r.close
      FileUtils.rm_rf(proj_dir)
    end
  end

  it "supports opt-in project-scoped C-lib (`lib` and `fun`) extraction, `# :showdoc:`, `# :nodoc:`, and `citrine docs --clibs`" do
    proj_dir = make_temp_editor_project
    begin
      FileUtils.mkdir_p(File.join(proj_dir, "c_src"))
      FileUtils.mkdir_p(File.join(proj_dir, "lib", "external_shard", "src"))

      # External shard `lib` under `lib/` MUST never leak into project docs even with `--clibs`!
      File.write(File.join(proj_dir, "lib", "external_shard", "src", "ext.cr"), <<-CR)
      lib LibExternalShard
        fun should_never_appear(x : Int32) : Int32
      end
      CR

      File.write(File.join(proj_dir, "c_src", "synth.c"), "int opl_step(int frames) { return frames * 2; }\n")

      File.write(File.join(proj_dir, "src", "c_bindings.cr"), <<-CR)
      # Project-local OPL2 FM synthesizer C17 bindings.
      @[Link("c_src/synth.c")]
      lib LibSynth
        SAMPLE_RATE = 22050
        type SynthHandle = Void*
        $active_voices = g_active_voices : LibC::Int

        @[Packed]
        struct VoiceState
          freq_hz : UInt16
          volume : UInt8
        end

        union RegWord
          raw : UInt32
          lo : UInt16
        end

        # Steps the FM synthesizer by `frames` samples.
        fun opl_step = OPL_Step(frames : LibC::Int) : LibC::Int

        # :nodoc:
        fun secret_internal_hook(ptr : Void*) : Void
      end

      # :showdoc:
      # Explicitly documented C library visible even without `--clibs`.
      lib LibAlwaysShown
        fun query_version : LibC::Int
      end

      # :nodoc:
      lib LibHiddenAlways
        fun hidden_fn : Void
      end

      # Two-way C-ABI callback exported from Crystal to C.
      fun crystal_audio_tick = CrystalAudioTick(samples : LibC::Int) : LibC::Int
        samples + 1
      end
      CR

      # 1. Default (`include_clibs: false`): hides `LibSynth` and `crystal_audio_tick`, honors `:showdoc:` on `LibAlwaysShown`
      default_bundle = Citrine::DocExtractor.extract_project(proj_dir, "Starblade", "main.cr", include_clibs: false)
      default_bundle.include_clibs.should be_false
      default_bundle.hidden_clib_count.should be >= 2
      def_names = default_bundle.types.map(&.full_name)
      def_names.should_not contain("LibSynth")
      def_names.should_not contain("LibSynth::VoiceState")
      def_names.should_not contain("LibHiddenAlways")
      def_names.should_not contain("LibExternalShard")
      def_names.should_not contain("LibC")
      def_names.should contain("LibAlwaysShown")
      shown_lib = default_bundle.types.find { |t| t.full_name == "LibAlwaysShown" }.not_nil!
      shown_lib.kind.should eq("lib")
      shown_lib.doc.should_not contain(":showdoc:")
      shown_lib.doc.should contain("Explicitly documented C library")
      shown_lib.functions.any? { |f| f.name == "query_version" }.should be_true
      default_bundle.types.any? { |t| t.functions.any? { |f| f.name == "crystal_audio_tick" } }.should be_false

      # 2. Opt-in (`include_clibs: true`): includes project `LibSynth`, C structs/unions, typedefs, extern vars, and top-level `fun` export,
      #    while still excluding `:nodoc:`, `lib/` external shards, and stdlib `LibC`!
      clib_bundle = Citrine::DocExtractor.extract_project(proj_dir, "Starblade", "main.cr", include_clibs: true)
      clib_bundle.include_clibs.should be_true
      clib_bundle.hidden_clib_count.should eq(0)
      clib_names = clib_bundle.types.map(&.full_name)
      clib_names.should contain("LibSynth")
      clib_names.should contain("LibSynth::VoiceState")
      clib_names.should contain("LibSynth::RegWord")
      clib_names.should contain("LibSynth::SynthHandle")
      clib_names.should contain("LibAlwaysShown")
      clib_names.should_not contain("LibHiddenAlways")
      clib_names.should_not contain("LibExternalShard")
      clib_names.should_not contain("LibC")

      synth = clib_bundle.types.find { |t| t.full_name == "LibSynth" }.not_nil!
      synth.kind.should eq("lib")
      synth.doc.should contain("Project-local OPL2 FM synthesizer")
      synth.annotations.any? { |a| a.includes?("Link") && a.includes?("c_src/synth.c") }.should be_true
      synth.constants.any? { |c| c.name == "SAMPLE_RATE" && c.value == "22050" }.should be_true
      synth.constants.any? { |c| c.name == "type SynthHandle" && c.value.includes?("Void") }.should be_true
      synth.properties.any? { |p| p.name == "$active_voices" && p.access == "extern" && p.default_value == "g_active_voices" }.should be_true
      synth.functions.any? { |f| f.name == "opl_step" && f.signature == "fun opl_step = OPL_Step(frames : LibC::Int) : LibC::Int" && f.kind == "cfun" }.should be_true
      synth.functions.any? { |f| f.name == "secret_internal_hook" }.should be_false

      vstate = clib_bundle.types.find { |t| t.full_name == "LibSynth::VoiceState" }.not_nil!
      vstate.kind.should eq("cstruct")
      vstate.annotations.should contain("@[Packed]")
      vstate.properties.any? { |p| p.name == "freq_hz" && p.type_name == "UInt16" }.should be_true

      rword = clib_bundle.types.find { |t| t.full_name == "LibSynth::RegWord" }.not_nil!
      rword.kind.should eq("cunion")

      top_c = clib_bundle.types.find { |t| t.full_name == "Top Level (src/c_bindings.cr)" }.not_nil!
      top_c.functions.any? { |f| f.name == "crystal_audio_tick" && f.kind == "cfun_export" && f.signature.includes?("CrystalAudioTick") }.should be_true

      # 3. `citrine docs` CLI (`--clibs`, `--format html|json|md`) and `citrine editor --clibs`
      repo_root = File.expand_path("../..", __DIR__)
      citrine_bin = {% if flag?(:win32) %}
                      File.join(repo_root, "bin", "citrine.exe")
                    {% else %}
                      File.join(repo_root, "bin", "citrine")
                    {% end %}

      out_default = File.join(proj_dir, "docs_default")
      out_clibs = File.join(proj_dir, "docs_clibs")
      Process.run(citrine_bin, ["docs", proj_dir, "-o", out_default, "--format", "json"]).success?.should be_true
      Process.run(citrine_bin, ["docs", proj_dir, "--clibs", "-o", out_clibs]).success?.should be_true
      Process.run(citrine_bin, ["docs", proj_dir, "--include-clibs", "-o", out_clibs, "--format", "md"]).success?.should be_true

      json_def = JSON.parse(File.read(File.join(out_default, "docs.json")))
      json_def["types"].as_a.any? { |t| t["full_name"].as_s == "LibSynth" }.should be_false

      html_clibs = File.read(File.join(out_clibs, "index.html"))
      html_clibs.should contain("LibSynth")
      html_clibs.should contain("OPL_Step")
      md_clibs = File.read(File.join(out_clibs, "API.md"))
      md_clibs.should contain("## `LibSynth` (LIB)")
      md_clibs.should contain("fun opl_step = OPL_Step")

      # Verify `citrine editor --clibs` mounts `.c` in `textFiles`, sets `includeClibs: true`, and serves `/api/local-project/docs`
      out_r, out_w = IO.pipe
      err_r, err_w = IO.pipe
      ed_proc = Process.new(citrine_bin, ["editor", proj_dir, "--clibs", "--port", "0", "--no-open"], chdir: repo_root, output: out_w, error: err_w)
      out_w.close
      err_w.close
      begin
        ed_port : Int32? = nil
        out_r.each_line do |line|
          if m = /URL:\s+http:\/\/127\.0\.0\.1:(\d+)\//.match(line)
            ed_port = m[1].to_i
          end
          break if line.includes?("Press Ctrl+C")
        end
        HTTP::Client.new("127.0.0.1", ed_port.not_nil!) do |client|
          manifest = JSON.parse(client.get("/api/local-project").body)
          manifest["includeClibs"].as_bool.should be_true
          manifest["textFiles"]["c_src/synth.c"].as_s.should contain("opl_step")

          docs_on = JSON.parse(client.get("/api/local-project/docs?clibs=1").body)
          docs_on["types"].as_a.any? { |t| t["full_name"].as_s == "LibSynth" }.should be_true

          docs_off = JSON.parse(client.get("/api/local-project/docs?clibs=0").body)
          docs_off["types"].as_a.any? { |t| t["full_name"].as_s == "LibSynth" }.should be_false
        end
      ensure
        ed_proc.terminate rescue nil
        ed_proc.wait rescue nil
        out_r.close
        err_r.close
      end
    ensure
      FileUtils.rm_rf(proj_dir)
    end
  end
end
