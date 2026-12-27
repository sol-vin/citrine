require "../spec_helper"
require "../../src/citrine/importers/fluorite_media"

describe "Citrine Generic 3D Room-Streaming, DSP, & Importer Pipeline" do
  describe Citrine::Importers::AudioDsp do
    it "applies overdrive, multi-band EQ, reverb, sidechain ducking, and extracts RMS envelopes" do
      sr = 24000
      len = sr # 1.0 second
      speech = Array(Float32).new(len) { |i| (Math.sin(2.0 * Math::PI * 220.0 * i.to_f64 / sr.to_f64) * 0.45).to_f32 }
      sidechain = Array(Float32).new(len) { |i| i >= sr // 2 ? 0.75_f32 : 0.0_f32 }

      chain = Citrine::Importers::AudioDsp::Chain.new
      chain.add(Citrine::Importers::AudioDsp::Distortion.new(
        mode: Citrine::Importers::AudioDsp::Distortion::Mode::Overdrive,
        pre_gain_db: 5.4_f32,
        drive: 0.16_f32
      ))
      chain.add(Citrine::Importers::AudioDsp::Reverb.new(room_size: 0.2_f32, damping: 0.33_f32, wet: 0.32_f32))
      chain.add(Citrine::Importers::AudioDsp::LowPassFilter.new(cutoff_hz: 5952.0_f32, resonance: 0.56_f32))
      chain.add(Citrine::Importers::AudioDsp::MultiBandEq.new([{125.0_f32, 3.0_f32}, {11000.0_f32, -9.0_f32}]))
      chain.process!(speech, sr)

      comp = Citrine::Importers::AudioDsp::Compressor.new(threshold_db: -20.0_f32, ratio: 5.0_f32, attack_ms: 4.0_f32, release_ms: 150.0_f32)
      comp.process_with_sidechain!(speech, sidechain, sr)

      # Second half should be ducked significantly compared to first half
      rms_first = Math.sqrt(speech[1000...6000].sum { |v| v.to_f64 * v.to_f64 } / 5000.0)
      rms_second = Math.sqrt(speech[16000...21000].sum { |v| v.to_f64 * v.to_f64 } / 5000.0)
      rms_second.should be < (rms_first * 0.65)

      times, env = Citrine::Importers::AudioDsp.extract_rms_envelope(speech, sr, 20.0_f32)
      times.size.should eq(20)
      env.size.should eq(20)
      env.first.should be > 0.1_f32
    end
  end

  describe Citrine::Importers::TextureConditioner do
    it "quantizes adaptive PSMT8 textures with alpha preservation and procedural noise/gradients" do
      rgba = Bytes.new(32 * 32 * 4)
      (32 * 32).times do |i|
        rgba[i * 4] = (i % 256).to_u8
        rgba[i * 4 + 1] = ((i * 3) % 256).to_u8
        rgba[i * 4 + 2] = 128_u8
        rgba[i * 4 + 3] = i < 64 ? 0_u8 : 255_u8
      end

      tex, translucent = Citrine::Importers::TextureConditioner.quantize_psmt8_adaptive(rgba, 32, 32)
      translucent.should be_false
      tex.format.should eq(Citrine::Importers::GSColorFormat::PSMT8)
      tex.pixels[0].should eq(0_u8)
      tex.pixels[500].should be > 0_u8
      tex.vram_bytes.should eq(32 * 32 + 1024)
    end
  end

  describe Citrine::Importers::FbxImporter do
    it "parses ASCII FBX geometry and subdivides large planar quads" do
      fbx_ascii = <<-FBX
      ; FBX 7.4.0 project file
      Geometry: 100, "Geometry::Quad", "Mesh" {
        Vertices: *12 {
          a: -10.0,0.0,-10.0, 10.0,0.0,-10.0, 10.0,0.0,10.0, -10.0,0.0,10.0
        }
        PolygonVertexIndex: *4 {
          a: 0, 1, 2, -4
        }
        UV: *8 {
          a: 0.0,0.0, 1.0,0.0, 1.0,1.0, 0.0,1.0
        }
      }
      FBX

      model = Citrine::Importers::FbxImporter.import(fbx_ascii.to_slice, "floor")
      model.meshes.size.should eq(1)
      model.meshes[0].triangle_count.should eq(2)

      Citrine::Importers::MeshImporter.subdivide_model!(model, max_edge: 6.0_f32, max_passes: 3)
      model.meshes[0].triangle_count.should be > 8
    end
  end

  describe Citrine::Importers::TscnImporter do
    it "parses multi-line properties and Godot 4 Curve3D [in, out, pos] points" do
      tscn = <<-TSCN
      [gd_scene format=3]

      [sub_resource type="Curve3D" id="Curve3D_1"]
      _data = {
      "points": PackedVector3Array(0, 0, 0, 0, 0, 0, -7, -11.5, 0, 0, 0, 0, 0, 0, 0, 7, -11.5, 0),
      "tilts": PackedFloat32Array(0, 0)
      }

      [node name="Root" type="Node3D"]
      text = "Line A
      Line B"
      TSCN

      doc = Citrine::Importers::TscnImporter.parse(tscn)
      curve = doc.sub_resources["Curve3D_1"]
      pts = Citrine::Importers::TscnImporter.sample_curve3d(curve, 5)
      pts.size.should eq(5)
      pts.first[0].should be_close(-7.0_f32, 0.01_f32)
      pts[2][0].should be_close(0.0_f32, 0.01_f32)
      pts.last[0].should be_close(7.0_f32, 0.01_f32)
    end

    it "normalizes mirrored UV scales, projects world triplanar UVs, and builds 6-face skybox cubemaps" do
      quad = Citrine::Importers::MeshImporter.create_subdivided_quad(10.0_f32, 10.0_f32, 2, 2, 0)
      Citrine::Importers::MeshImporter.apply_uv_transform!(quad, -1.0_f32, 1.0_f32)
      quad.texcoords[0].should be_close(1.0_f32, 0.001_f32)
      quad.texcoords[4].should be_close(0.0_f32, 0.001_f32)

      floor = Citrine::Importers::MeshImporter.create_subdivided_quad(20.0_f32, 20.0_f32, 4, 4, 0)
      rot_floor = StaticArray[
        0.0_f32, -1.0_f32, 0.0_f32, 0.0_f32,
        0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32,
        -1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32,
        0.0_f32, -5.0_f32, 0.0_f32, 1.0_f32,
      ]
      Citrine::Importers::MeshImporter.apply_triplanar_uvs!(floor, rot_floor, true, {0.5_f32, 0.5_f32, 0.5_f32})
      floor.texcoords.all? { |c| c >= 0.0_f32 && c <= 5.0_f32 }.should be_true

      sky_faces = Citrine::Importers::MeshImporter.create_skybox_cubemap_meshes(150.0_f32, StaticArray[0, 1, 2, 3, 4, 5], subdiv: 4, face_tex_dim: 128)
      sky_faces.size.should eq(6)
      sky_faces[0].triangle_count.should eq(32)
    end
  end

  describe "Contiguous Per-Room Disc Layout Verification" do
    it "packs [OVL -> Static Assets -> CAS Stream] into a single zero-gap LBA extent per room" do
      manifest = Citrine::ISO::DiscManifest.new
      manifest.require_contiguous_zones = true

      z1 = manifest.ensure_zone("room_alpha", "R01_ALPHA.PAK")
      z1.contiguous = true
      z1.overlay_target = "ovl/r01_alpha.ovl"
      z1.place_patterns << "assets/rooms/alpha/**"
      z1.stream_patterns << "assets/rooms/alpha/music.cas"

      z2 = manifest.ensure_zone("room_beta", "R02_BETA.PAK")
      z2.contiguous = true
      z2.overlay_target = "ovl/r02_beta.ovl"
      z2.place_patterns << "assets/rooms/beta/**"
      z2.stream_patterns << "assets/rooms/beta/music.cas"

      raw_assets = {
        "ovl/r01_alpha.ovl"             => Bytes.new(3000, 0xAA_u8),
        "assets/rooms/alpha/wall.cbt"   => Bytes.new(4096, 0x11_u8),
        "assets/rooms/alpha/world.ccol" => Citrine::Importers::CollisionBaker.encode([
          Citrine::Importers::CollisionBaker::ColliderSpec.new(kind: Citrine::Importers::CollisionBaker::ShapeKind::AABB),
        ]),
        "assets/rooms/alpha/music.cas" => Bytes.new(18432, 0x55_u8),
        "ovl/r02_beta.ovl"             => Bytes.new(2500, 0xBB_u8),
        "assets/rooms/beta/data.bin"   => Bytes.new(1024, 0x22_u8),
        "assets/rooms/beta/music.cas"  => Bytes.new(18432, 0x66_u8),
      }

      planned, _, _ = Citrine::ISO::DiscLayoutPlanner.plan_assets(raw_assets, manifest: manifest, pack_unclaimed: true)
      cursor = 40_u32
      planned.each_with_index do |it, idx|
        it.start_lba = cursor
        planned[idx] = it
        cursor += it.sector_count
      end

      report = Citrine::ISO::DiscLayoutPlanner::LayoutReport.new(
        items: planned,
        toc_entries: [] of Citrine::ISO::PakBuilder::DiscTocEntry,
        total_sectors: cursor,
        replica_count: 0,
        replica_bytes: 0_u64
      )
      report.verify_contiguous_zones!(manifest).should be_true

      pak1 = planned.find { |it| it.iso_path == "R01_ALPHA.PAK" }.not_nil!.pak_archive.not_nil!
      pak1.entries.first.asset_kind.should eq(Citrine::ISO::PakBuilder::KIND_OVL)
      pak1.entries.last.asset_kind.should eq(Citrine::ISO::PakBuilder::KIND_CAS)
    end
  end

  describe "Bytecode Compilation of 3D Runtime Modules" do
    it "compiles programs requiring billboard3d, particles3d, collision3d, and fps cleanly" do
      src = <<-CRYSTAL
      require "citrine"
      require "citrine/billboard3d"
      require "citrine/particles3d"
      require "citrine/collision3d"
      require "citrine/fps"

      world = Citrine::Collision3D::CollisionWorld3D.new(16, 0)
      world.add_aabb(Vector3.new(0.0_f32, -5.0_f32, 0.0_f32), Vector3.new(12.5_f32, 0.5_f32, 12.5_f32))
      fps = Citrine::FPS::FPSController3D.new(Vector3.new(0.0_f32, -2.0_f32, 0.0_f32))
      emitter = Citrine::Particles3D::ParticleEmitter3D.new(32)

      fps.step(world, 0.016_f32)
      emitter.step(0.016_f32)
      tex = Texture.new(1_u32, 64, 64)
      Citrine::Billboard3D.clear_queue
      Citrine::Billboard3D.draw(fps.camera, tex, Vector3.zero, 1.0_f32, 2.0_f32)
      emitter.draw(fps.camera)
      emitter.free!
      world.free!
      CRYSTAL

      prog = Citrine::DslParser.new.parse(src)
      compiler = Citrine::BytecodeCompiler.new
      cbc = compiler.compile(prog)
      cbc.size.should be > 128
    end
  end
end
