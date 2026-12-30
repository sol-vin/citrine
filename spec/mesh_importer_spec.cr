require "./spec_helper"

describe Citrine::Importers::MeshImporter do
  it "imports Wavefront OBJ and exports Citrine Binary Mesh (.cbm)" do
    sample_obj = <<-OBJ
    # Cube sample
    v 0.0 0.0 0.0
    v 1.0 0.0 0.0
    v 1.0 1.0 0.0
    vt 0.0 0.0
    vt 1.0 0.0
    vt 1.0 1.0
    vn 0.0 0.0 1.0
    vn 0.0 0.0 1.0
    vn 0.0 0.0 1.0
    f 1/1/1 2/2/2 3/3/3
    OBJ

    mesh = Citrine::Importers::MeshImporter.import_obj(sample_obj, "test_triangle")
    mesh.vertex_count.should eq(3)
    mesh.index_count.should eq(3)
    mesh.vertices.size.should eq(9)
    mesh.vertices[0].should eq(0.0_f32)
    mesh.vertices[3].should eq(1.0_f32)
    mesh.vertices[7].should eq(1.0_f32)

    cbm_bytes = mesh.to_cbm
    cbm_bytes.size.should be > 32
    # Verify CBM1 magic
    String.new(cbm_bytes[0..3]).should eq("CBM1")

    # Verify 16-byte aligned vertex stride (32 bytes per vertex)
    Citrine::Importers::MeshVertex::STRIDE.should eq(32)
    (Citrine::Importers::MeshVertex::STRIDE % 16).should eq(0)
  end

  it "imports glTF JSON format into indexed mesh" do
    gltf_json = <<-JSON
    {
      "asset": { "version": "2.0" },
      "meshes": [
        {
          "name": "gltf_quad",
          "primitives": [
            {
              "mode": 4,
              "attributes": {
                "POSITION": 0
              }
            }
          ]
        }
      ]
    }
    JSON

    mesh = Citrine::Importers::MeshImporter.import_gltf(gltf_json)
    mesh.name.should eq("gltf_quad")
    cbm = mesh.to_cbm
    String.new(cbm[0..3]).should eq("CBM1")
  end

  it "imports binary GLB container and decodes geometry, materials, and UVs" do
    # 1. Build synthetic BIN chunk (3 positions = 36 bytes, 3 UVs = 24 bytes, 3 indices = 6 bytes)
    bin_io = IO::Memory.new
    # Positions (Float32): (0, 0, 0), (2, 0, 0), (0, 3, 0)
    [0.0_f32, 0.0_f32, 0.0_f32, 2.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 3.0_f32, 0.0_f32].each do |f|
      bin_io.write_bytes(f, IO::ByteFormat::LittleEndian)
    end
    # UVs (Float32): (0.0, 0.0), (1.0, 0.0), (0.0, 1.0)
    [0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32].each do |f|
      bin_io.write_bytes(f, IO::ByteFormat::LittleEndian)
    end
    # Indices (UInt16): 0, 1, 2
    [0_u16, 1_u16, 2_u16].each do |idx|
      bin_io.write_bytes(idx, IO::ByteFormat::LittleEndian)
    end
    bin_bytes = bin_io.to_slice

    # 2. Build JSON chunk
    json_text = <<-JSON
    {
      "asset": { "version": "2.0" },
      "buffers": [ { "byteLength": #{bin_bytes.size} } ],
      "bufferViews": [
        { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
        { "buffer": 0, "byteOffset": 36, "byteLength": 24 },
        { "buffer": 0, "byteOffset": 60, "byteLength": 6 }
      ],
      "accessors": [
        { "bufferView": 0, "byteOffset": 0, "componentType": 5126, "count": 3, "type": "VEC3" },
        { "bufferView": 1, "byteOffset": 0, "componentType": 5126, "count": 3, "type": "VEC2" },
        { "bufferView": 2, "byteOffset": 0, "componentType": 5123, "count": 3, "type": "SCALAR" }
      ],
      "materials": [
        {
          "name": "red_glow",
          "pbrMetallicRoughness": {
            "baseColorFactor": [1.0, 0.2, 0.1, 1.0]
          },
          "doubleSided": true
        }
      ],
      "meshes": [
        {
          "name": "hero_ship",
          "primitives": [
            {
              "material": 0,
              "indices": 2,
              "attributes": {
                "POSITION": 0,
                "TEXCOORD_0": 1
              }
            }
          ]
        }
      ]
    }
    JSON
    json_bytes = json_text.to_slice

    # 3. Assemble GLB container
    glb_io = IO::Memory.new
    # 12-byte header
    glb_io.write("glTF".to_slice)
    glb_io.write_bytes(2_u32, IO::ByteFormat::LittleEndian) # Version 2
    total_len = 12 + 8 + json_bytes.size + 8 + bin_bytes.size
    glb_io.write_bytes(total_len.to_u32, IO::ByteFormat::LittleEndian)

    # Chunk 0: JSON
    glb_io.write_bytes(json_bytes.size.to_u32, IO::ByteFormat::LittleEndian)
    glb_io.write("JSON".to_slice)
    glb_io.write(json_bytes)

    # Chunk 1: BIN
    glb_io.write_bytes(bin_bytes.size.to_u32, IO::ByteFormat::LittleEndian)
    glb_io.write("BIN\0".to_slice)
    glb_io.write(bin_bytes)

    # 4. Import GLB
    model = Citrine::Importers::MeshImporter.import_glb(glb_io.to_slice, "test_glb")
    model.meshes.size.should eq(1)
    model.materials.size.should eq(1)

    mesh = model.meshes[0]
    mesh.name.should eq("hero_ship")
    mesh.vertex_count.should eq(3)
    mesh.indices.should eq([0_u16, 1_u16, 2_u16])
    mesh.vertices[0].should eq(0.0_f32)
    mesh.vertices[3].should eq(2.0_f32)
    mesh.vertices[7].should eq(3.0_f32)

    # UV checks
    mesh.texcoords[0].should eq(0.0_f32)
    mesh.texcoords[2].should eq(1.0_f32)

    # Material checks
    mat = model.materials[0]
    mat.name.should eq("red_glow")
    mat.diffuse_color[0].should eq(255_u8) # Red ~ 1.0 * 255
    mat.cull_mode.should eq(0_u8)          # doubleSided == true -> CullMode::None

    # 5. Export to CBM2 format and verify header
    cbm2 = model.to_cbm
    String.new(cbm2[0..3]).should eq("CBM2")
    version = IO::ByteFormat::LittleEndian.decode(UInt16, cbm2[4..5])
    version.should eq(2_u16)
    mat_count = IO::ByteFormat::LittleEndian.decode(UInt16, cbm2[6..7])
    mat_count.should eq(1_u16)
    mesh_count = IO::ByteFormat::LittleEndian.decode(UInt16, cbm2[8..9])
    mesh_count.should eq(1_u16)
  end

  it "pops skybox cubemap and inward box vertices slightly inward to seal edge seams" do
    mats = StaticArray[0, 1, 2, 3, 4, 5]
    faces = Citrine::Importers::MeshImporter.create_skybox_cubemap_meshes(100.0_f32, mats, subdiv: 4, face_tex_dim: 256)
    faces.size.should eq(6)

    # Side faces 0..3 sit popped inward at ±99.5 while extending tangentially to ±100.5
    faces[0].bounds.min_x.should be_close(-99.5_f32, 0.01_f32)
    faces[0].bounds.max_z.should be_close(100.5_f32, 0.01_f32)
    faces[0].bounds.max_y.should be_close(100.5_f32, 0.01_f32)
    faces[2].bounds.max_z.should be_close(99.5_f32, 0.01_f32)
    faces[2].bounds.min_x.should be_close(-100.5_f32, 0.01_f32)

    # Top/Bottom faces 4..5 sit popped inward at ±99.0 while extending tangentially to ±101.2
    faces[4].bounds.max_y.should be_close(99.0_f32, 0.01_f32)
    faces[4].bounds.max_x.should be_close(101.2_f32, 0.01_f32)
    faces[5].bounds.min_y.should be_close(-99.0_f32, 0.01_f32)

    inward_box = Citrine::Importers::MeshImporter.create_box(10.0_f32, 10.0_f32, 10.0_f32, 0, inward: true)
    inward_box.vertex_count.should eq(24)
    # First face (+Z) is popped slightly inward (< 5.0) while spanning full [-5.0, +5.0] tangentially
    inward_box.vertices[2].should be < 5.0_f32
    inward_box.vertices[2].should be > 4.99_f32
  end

  it "imports multi-material Wavefront OBJ + .mtl with negative indices, UV scale/offset, and CBM2 round-trip" do
    tmp_dir = File.tempname("obj_mtl_spec")
    Dir.mkdir_p(tmp_dir)
    begin
      File.write(File.join(tmp_dir, "props.mtl"), <<-MTL)
        newmtl pixel_wood
        Kd 0.8 0.5 0.25
        d 1.0
        map_Kd -s 2.0 3.0 -o 0.25 0.5 -clamp on wood.png

        newmtl glass_pane
        Kd 0.4 0.8 1.0
        Tr 0.5
      MTL

      obj_src = <<-OBJ
        mtllib props.mtl
        usemtl pixel_wood
        v 0.0 0.0 0.0
        v 2.0 0.0 0.0
        v 2.0 2.0 0.0
        vt 0.0 0.0
        vt 1.0 0.0
        vt 1.0 1.0
        f -3/-3 -2/-2 -1/-1
        usemtl glass_pane
        v 0.0 0.0 1.0
        v 1.0 0.0 1.0
        v 0.0 1.0 1.0
        f -3 -2 -1
      OBJ

      mdl = Citrine::Importers::MeshImporter.import_obj_model(obj_src, "multi_obj", base_dir: tmp_dir, flip_v: true)
      mdl.meshes.size.should eq(2)
      mdl.materials.size.should eq(2)

      m_wood = mdl.materials[mdl.meshes[0].material_index]
      m_wood.name.should eq("pixel_wood")
      m_wood.clamp_u.should be_true
      m_wood.clamp_v.should be_true
      m_wood.texture_path.should eq("wood.png")

      m_glass = mdl.materials[mdl.meshes[1].material_index]
      m_glass.name.should eq("glass_pane")
      m_glass.blend_mode.should eq(1_u8)

      # Verify missing `vn` generated valid unit surface normals
      mdl.meshes[0].normals[2].abs.should be_close(1.0_f32, 0.01_f32)

      # Verify UV transform (-s 2 3 -o 0.25 0.5) & CBM2 long texture path ("CTEX") + COLOR_0 round-trip
      m_wood.texture_path = "models/textures/long_directory_name/wood_albedo_256.cbt"
      mdl.meshes[0].colors = [255_u8, 128_u8, 64_u8, 255_u8, 200_u8, 200_u8, 200_u8, 255_u8, 100_u8, 150_u8, 250_u8, 255_u8]
      cbm2 = Citrine::Importers::MeshImporter.export_cbm2(mdl)
      round = Citrine::Importers::MeshImporter.import_cbm(cbm2, "round_trip")
      round.meshes.size.should eq(2)
      round.materials[0].texture_path.should eq("models/textures/long_directory_name/wood_albedo_256.cbt")
      round.materials[0].clamp_u.should be_true
      round.meshes[0].colors.size.should eq(12)
      round.meshes[0].colors[1].should eq(128_u8)
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end

  it "imports glTF 2.0 with external .bin, hierarchical multi-node scene transforms, quantized UVs, KHR_texture_transform, samplers, and COLOR_0" do
    tmp_dir = File.tempname("gltf_hier_spec")
    Dir.mkdir_p(tmp_dir)
    begin
      bin_io = IO::Memory.new
      # 3 float32 positions (36 B): (0,0,0), (1,0,0), (0,1,0)
      [0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32, 0.0_f32, 0.0_f32, 1.0_f32, 0.0_f32].each do |f|
        bin_io.write_bytes(f, IO::ByteFormat::LittleEndian)
      end
      # 3 normalized USHORT (5123) UV pairs (12 B -> padded to 12 B): (0,0), (65535, 0), (0, 65535)
      [0_u16, 0_u16, 65535_u16, 0_u16, 0_u16, 65535_u16].each do |u|
        bin_io.write_bytes(u, IO::ByteFormat::LittleEndian)
      end
      # 3 normalized UBYTE (5121) VEC4 COLOR_0 (12 B)
      [255_u8, 64_u8, 32_u8, 255_u8, 32_u8, 255_u8, 64_u8, 255_u8, 64_u8, 32_u8, 255_u8, 255_u8].each do |c|
        bin_io.write_byte(c)
      end
      File.write(File.join(tmp_dir, "geom data.bin"), bin_io.to_slice)

      gltf_json = <<-JSON
      {
        "asset": { "version": "2.0" },
        "buffers": [ { "uri": "geom%20data.bin", "byteLength": #{bin_io.size} } ],
        "bufferViews": [
          { "buffer": 0, "byteOffset": 0, "byteLength": 36 },
          { "buffer": 0, "byteOffset": 36, "byteLength": 12 },
          { "buffer": 0, "byteOffset": 48, "byteLength": 12 }
        ],
        "accessors": [
          { "bufferView": 0, "componentType": 5126, "count": 3, "type": "VEC3" },
          { "bufferView": 1, "componentType": 5123, "normalized": true, "count": 3, "type": "VEC2" },
          { "bufferView": 2, "componentType": 5121, "normalized": true, "count": 3, "type": "VEC4" }
        ],
        "samplers": [
          { "magFilter": 9728, "minFilter": 9728, "wrapS": 33071, "wrapT": 33071 }
        ],
        "images": [ { "uri": "atlas.png" } ],
        "textures": [ { "sampler": 0, "source": 0 } ],
        "materials": [
          {
            "name": "retro_cutout",
            "alphaMode": "MASK",
            "alphaCutoff": 0.5,
            "extensions": { "KHR_materials_unlit": {} },
            "pbrMetallicRoughness": {
              "baseColorTexture": {
                "index": 0,
                "extensions": {
                  "KHR_texture_transform": {
                    "offset": [0.25, 0.5],
                    "scale": [0.5, 0.5]
                  }
                }
              }
            }
          }
        ],
        "meshes": [
          {
            "name": "wing",
            "primitives": [
              {
                "material": 0,
                "attributes": { "POSITION": 0, "TEXCOORD_0": 1, "COLOR_0": 2 }
              }
            ]
          }
        ],
        "nodes": [
          { "name": "root", "translation": [0.0, 10.0, 0.0], "children": [1, 2] },
          { "name": "left_wing", "translation": [-5.0, 0.0, 0.0], "mesh": 0 },
          { "name": "right_wing", "translation": [5.0, 0.0, 0.0], "scale": [-1.0, 1.0, 1.0], "mesh": 0 }
        ],
        "scenes": [ { "nodes": [0] } ],
        "scene": 0
      }
      JSON

      mdl = Citrine::Importers::MeshImporter.import_gltf_model(gltf_json, nil, "hier_ship", base_dir: tmp_dir)
      # Both child nodes instantiate mesh 0 into world space (2 per-node sub-meshes, 6 vertices, 2 triangles total)
      mdl.meshes.size.should eq(2)
      mdl.meshes.sum(&.vertex_count).should eq(6)
      mdl.meshes.sum(&.triangle_count).should eq(2)
      mdl.bounds.min_y.should be_close(10.0_f32, 0.001_f32)
      mdl.bounds.min_x.should be_close(-5.0_f32, 0.001_f32)
      mdl.bounds.max_x.should be_close(5.0_f32, 0.001_f32)

      mesh = mdl.meshes[0]
      # Verify KHR_texture_transform applied to normalized USHORT UVs: (1.0 * 0.5 + 0.25 = 0.75)
      mesh.texcoords[0].should be_close(0.25_f32, 0.001_f32)
      mesh.texcoords[2].should be_close(0.75_f32, 0.001_f32)

      # Verify COLOR_0 preserved
      mesh.has_vertex_colors?.should be_true
      mesh.colors[0].should eq(255_u8)
      mesh.colors[1].should eq(64_u8)

      # Verify sampler NEAREST + CLAMP_TO_EDGE + MASK + KHR_materials_unlit
      mat = mdl.materials[0]
      mat.nearest_filter.should be_true
      mat.clamp_u.should be_true
      mat.clamp_v.should be_true
      mat.alpha_mask.should be_true
      mat.unlit.should be_true
    ensure
      FileUtils.rm_rf(tmp_dir)
    end
  end

  it "imports Collada (.dae Z_UP) and ASCII/Binary Stereolithography (.stl)" do
    dae_xml = <<-XML
      <?xml version="1.0" encoding="utf-8"?>
      <COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
        <asset>
          <unit name="centimeter" meter="0.01"/>
          <up_axis>Z_UP</up_axis>
        </asset>
        <library_effects>
          <effect id="fx_gold">
            <profile_COMMON>
              <technique sid="COMMON">
                <phong>
                  <diffuse><color>1.0 0.8 0.2 1.0</color></diffuse>
                </phong>
              </technique>
            </profile_COMMON>
          </effect>
        </library_effects>
        <library_materials>
          <material id="mat_gold" name="Gold"><instance_effect url="#fx_gold"/></material>
        </library_materials>
        <library_geometries>
          <geometry id="g1" name="Tri">
            <mesh>
              <source id="p"><float_array id="pa" count="9">0 0 0 100 0 0 0 0 200</float_array>
                <technique_common><accessor source="#pa" count="3" stride="3"><param name="X"/><param name="Y"/><param name="Z"/></accessor></technique_common>
              </source>
              <vertices id="v"><input semantic="POSITION" source="#p"/></vertices>
              <triangles material="sym_gold" count="1">
                <input semantic="VERTEX" source="#v" offset="0"/>
                <p>0 1 2</p>
              </triangles>
            </mesh>
          </geometry>
        </library_geometries>
        <library_visual_scenes>
          <visual_scene id="Scene">
            <node id="n1">
              <instance_geometry url="#g1">
                <bind_material><technique_common><instance_material symbol="sym_gold" target="#mat_gold"/></technique_common></bind_material>
              </instance_geometry>
            </node>
          </visual_scene>
        </library_visual_scenes>
      </COLLADA>
    XML

    dae_mdl = Citrine::Importers::ColladaImporter.import(dae_xml, "test_dae")
    dae_mdl.meshes.size.should eq(1)
    # 200 cm along Z_UP -> 2.0 m along Y_UP!
    dae_mdl.bounds.max_y.should be_close(2.0_f32, 0.01_f32)
    dae_mdl.materials[0].diffuse_color[0].should eq(255_u8)
    dae_mdl.materials[0].diffuse_color[1].should eq(204_u8)

    ascii_stl = <<-STL
      solid pyramid
        facet normal 0 0 1
          outer loop
            vertex 0 0 10
            vertex 5 0 0
            vertex 0 5 0
          endloop
        endfacet
      endsolid pyramid
    STL
    stl_mdl = Citrine::Importers::StlImporter.import(ascii_stl.to_slice, "test_stl")
    stl_mdl.meshes.size.should eq(1)
    stl_mdl.meshes[0].triangle_count.should eq(1)
    stl_mdl.bounds.max_y.should be_close(10.0_f32, 0.01_f32)

    # Also test real Binary STL asset from 23_model_viewer
    bin_stl_path = "examples/advanced/03_multi_format_model_viewer/models_src/stl/fountainRound.stl"
    if File.file?(bin_stl_path)
      bin_stl = Citrine::Importers::StlImporter.import(File.read(bin_stl_path).to_slice, "fountain")
      bin_stl.meshes.size.should be >= 1
      bin_stl.meshes.sum(&.triangle_count).should be > 50
    end
  end

  it "decodes real PNG textures via pure-Crystal ImageImporter.import_png" do
    png_path = "examples/advanced/03_multi_format_model_viewer/models_src/gltf/dungeon_texture.png"
    if File.file?(png_path)
      tex = Citrine::Importers::ImageImporter.import_png(File.read(png_path).to_slice)
      tex.width.should be > 16
      tex.height.should be > 16
      # Verify decoded pixels are genuine color data (not all-255 stub white)
      has_non_white = tex.pixels.any? { |b| b < 240_u8 }
      has_non_white.should be_true
    end
  end
end
