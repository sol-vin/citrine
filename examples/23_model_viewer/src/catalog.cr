# ==============================================================================
# Runtime Binary 3D Model Catalog (`CMDL` v1) for `23_model_viewer`
# ==============================================================================

class ModelEntry
  property index : Int32
  property num_label : String
  property mesh_count : Int32
  property material_count : Int32
  property texture_count : Int32
  property feat_flags : Int32
  property vertex_count : Int32
  property triangle_count : Int32
  property cbm_bytes : Int32
  property vram_blocks : Int32
  property min_x : Float32
  property min_y : Float32
  property min_z : Float32
  property max_x : Float32
  property max_y : Float32
  property max_z : Float32
  property center_x : Float32
  property center_y : Float32
  property center_z : Float32
  property norm_scale : Float32
  property acc_r : Int32
  property acc_g : Int32
  property acc_b : Int32
  property swatch_count : Int32
  property swatches_rgb : Array(Int32) # Flat [r0, g0, b0, r1, g1, b1, ...]
  property title : String
  property category : String
  property author : String
  property format_tag : String
  property dims_label : String
  property materials_label : String
  property cbm_path : String
  property subtitle_label : String
  property poly_label : String
  property mesh_mat_label : String
  property mem_label : String
  property features_label : String

  def initialize(
    @index : Int32,
    @num_label : String,
    @mesh_count : Int32,
    @material_count : Int32,
    @texture_count : Int32,
    @feat_flags : Int32,
    @vertex_count : Int32,
    @triangle_count : Int32,
    @cbm_bytes : Int32,
    @vram_blocks : Int32,
    @min_x : Float32,
    @min_y : Float32,
    @min_z : Float32,
    @max_x : Float32,
    @max_y : Float32,
    @max_z : Float32,
    @center_x : Float32,
    @center_y : Float32,
    @center_z : Float32,
    @norm_scale : Float32,
    @acc_r : Int32,
    @acc_g : Int32,
    @acc_b : Int32,
    @swatch_count : Int32,
    @swatches_rgb : Array(Int32),
    @title : String,
    @category : String,
    @author : String,
    @format_tag : String,
    @dims_label : String,
    @materials_label : String,
    @cbm_path : String,
    @subtitle_label : String,
    @poly_label : String,
    @mesh_mat_label : String,
    @mem_label : String,
    @features_label : String,
  )
  end
end

class ModelCatalog
  getter models : Array(ModelEntry)
  getter total_textures : Int32

  def initialize(@models : Array(ModelEntry), @total_textures : Int32)
  end

  private def self.two_digit(n : Int32) : String
    n < 10 ? "0#{n}" : "#{n}"
  end

  private def self.build_features_label(flags : Int32, mat_cnt : Int32) : String
    has_tex = (flags & 1) != 0
    has_col = (flags & 2) != 0
    has_alpha = (flags & 4) != 0
    has_2side = (flags & 16) != 0

    base = has_tex ? "UV TEXTURED" : (mat_cnt > 1 ? "MULTI-MAT" : "SOLID MESH")
    if has_col && has_alpha
      "#{base} • VTX COLOR • ALPHA"
    elsif has_col
      "#{base} • VTX COLOR"
    elsif has_alpha
      "#{base} • ALPHA MASK"
    elsif has_2side
      "#{base} • 2-SIDED"
    else
      "#{base} • GOURAUD"
    end
  end

  def self.load(path : String) : ModelCatalog
    fs = FileStream.new(path)
    magic = fs.read_string(4)
    raise "Invalid catalog.bin magic" if magic != "CMDL"

    _ver = fs.read_u16
    cnt = fs.read_u16
    tot_tex = fs.read_u16
    _hdr_flags = fs.read_u16

    list = Array(ModelEntry).new(cnt)
    i = 0
    while i < cnt
      m_cnt = fs.read_u16
      mat_cnt = fs.read_u16
      tex_cnt = fs.read_u16
      fl = fs.read_u16
      v_cnt = fs.read_i32
      tri_cnt = fs.read_i32
      cbm_b = fs.read_i32
      vram_blk = fs.read_i32

      mn_x = fs.read_f32
      mn_y = fs.read_f32
      mn_z = fs.read_f32
      mx_x = fs.read_f32
      mx_y = fs.read_f32
      mx_z = fs.read_f32
      cx = fs.read_f32
      cy = fs.read_f32
      cz = fs.read_f32
      n_scale = fs.read_f32

      ar = fs.read_u8
      ag = fs.read_u8
      ab = fs.read_u8
      sw_cnt = fs.read_u8

      sw_arr = Array(Int32).new(12)
      si = 0
      while si < 12
        sw_arr << fs.read_u8
        si += 1
      end

      title = fs.read_string(fs.read_u16)
      cat = fs.read_string(fs.read_u16)
      auth = fs.read_string(fs.read_u16)
      fmt = fs.read_string(fs.read_u16)
      dims = fs.read_string(fs.read_u16)
      mats_lbl = fs.read_string(fs.read_u16)
      cbm_p = fs.read_string(fs.read_u16)

      cbm_kb = (cbm_b + 1023) >> 10
      vram_kb = (vram_blk + 3) >> 2
      sub_lbl = "#{cat}  •  #{auth}"
      poly_lbl = "#{tri_cnt} TRIS • #{v_cnt} VERTS"
      mm_lbl = "#{m_cnt} MESH • #{mat_cnt} MAT • #{tex_cnt} TEX"
      mem_lbl = vram_kb > 0 ? "#{cbm_kb} KB CBM • #{vram_kb} KB TEX" : "#{cbm_kb} KB CBM • 0 KB TEX"
      feat_lbl = build_features_label(fl, mat_cnt)

      list << ModelEntry.new(
        i,
        two_digit(i + 1),
        m_cnt,
        mat_cnt,
        tex_cnt,
        fl,
        v_cnt,
        tri_cnt,
        cbm_b,
        vram_blk,
        mn_x, mn_y, mn_z,
        mx_x, mx_y, mx_z,
        cx, cy, cz,
        n_scale,
        ar, ag, ab,
        sw_cnt,
        sw_arr,
        title,
        cat,
        auth,
        fmt,
        dims,
        mats_lbl,
        cbm_p,
        sub_lbl,
        poly_lbl,
        mm_lbl,
        mem_lbl,
        feat_lbl
      )
      i += 1
    end

    fs.close
    ModelCatalog.new(list, tot_tex)
  end
end
