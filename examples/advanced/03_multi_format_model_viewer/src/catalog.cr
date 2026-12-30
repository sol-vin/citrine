# ==============================================================================
# Zero-GC Atomic Slab 3D Model Catalog (`CMDL` v2) for `23_model_viewer`
# ==============================================================================
# Holds the entire binary catalog (even 5,000+ models) inside ONE atomic
# `FLAG_NO_SCAN` `Bytes` buffer in EE RDRAM and materializes `ModelEntry`
# objects lazily via an O(1) 4-byte-aligned offset table + 16-slot ring cache.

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
  property swatches_rgb : Array(Int32)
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
  getter model_count : Int32
  getter total_textures : Int32
  getter pack_count : Int32
  getter total_triangles : Int32
  getter count_digits : Int32
  getter count_label : String
  @blob : Bytes
  @cache_entries : Array(ModelEntry?)
  @cache_indices : Array(Int32)

  def initialize(
    @blob : Bytes,
    @model_count : Int32,
    @total_textures : Int32,
    @pack_count : Int32,
    @total_triangles : Int32,
  )
    @count_digits = if @model_count >= 10_000
                      5
                    elsif @model_count >= 1_000
                      4
                    elsif @model_count >= 100
                      3
                    else
                      2
                    end
    @count_label = pad_number(@model_count, @count_digits)
    @cache_entries = Array(ModelEntry?).new(16, nil)
    @cache_indices = Array(Int32).new(16, -1)
  end

  def pad_number(n : Int32, digits : Int32) : String
    if digits == 2
      n < 10 ? "0#{n}" : "#{n}"
    elsif digits == 3
      if n < 10
        "00#{n}"
      elsif n < 100
        "0#{n}"
      else
        "#{n}"
      end
    elsif digits == 4
      if n < 10
        "000#{n}"
      elsif n < 100
        "00#{n}"
      elsif n < 1000
        "0#{n}"
      else
        "#{n}"
      end
    else
      if n < 10
        "0000#{n}"
      elsif n < 100
        "000#{n}"
      elsif n < 1000
        "00#{n}"
      elsif n < 10_000
        "0#{n}"
      else
        "#{n}"
      end
    end
  end

  def self.load(path : String) : ModelCatalog
    sz = File.size(path)
    raise "Catalog file missing" if sz < 16
    blob = Bytes.new(sz)
    fs = FileStream.new(path)
    fs.read_slice(blob, sz)
    fs.close

    if blob[0] != 67_u8 || blob[1] != 77_u8 || blob[2] != 68_u8 || blob[3] != 76_u8
      raise "Invalid CMDL catalog magic"
    end

    ver = blob[4].to_i32 | (blob[5].to_i32 << 8)
    raise "Unsupported CMDL version" if ver != 2

    m_cnt = blob[6].to_i32 | (blob[7].to_i32 << 8)
    t_cnt = blob[8].to_i32 | (blob[9].to_i32 << 8)
    p_cnt = blob[10].to_i32 | (blob[11].to_i32 << 8)
    tot_tris = (blob.to_unsafe + 12).as(Pointer(Int32))[0]

    ModelCatalog.new(blob, m_cnt, t_cnt, p_cnt, tot_tris)
  end

  private def record_offset(idx : Int32) : Int32
    (@blob.to_unsafe + 16 + (idx << 2)).as(Pointer(Int32))[0]
  end

  private def pack_start_at(p_idx : Int32) : Int32
    off = 16 + (@model_count << 2) + (p_idx << 1)
    @blob[off].to_i32 | (@blob[off + 1].to_i32 << 8)
  end

  private def read_u16(off : Int32) : Int32
    @blob[off].to_i32 | (@blob[off + 1].to_i32 << 8)
  end

  private def build_features_label(flags : Int32, mat_cnt : Int32) : String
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

  # O(1) lazy decoding of `ModelEntry` with a 16-slot direct-mapped cache (zero per-frame heap churn!).
  def entry_at(idx : Int32) : ModelEntry
    clamped = idx.clamp(0, @model_count - 1)
    slot = clamped & 15
    if @cache_indices[slot] == clamped
      if hit = @cache_entries[slot]
        return hit
      end
    end

    roff = record_offset(clamped)
    base_ptr = @blob.to_unsafe + roff

    m_cnt = read_u16(roff)
    mat_cnt = read_u16(roff + 2)
    tex_cnt = read_u16(roff + 4)
    fl = read_u16(roff + 6)

    i32_ptr = base_ptr.as(Pointer(Int32))
    v_cnt = i32_ptr[2]
    tri_cnt = i32_ptr[3]
    cbm_b = i32_ptr[4]
    vram_blk = i32_ptr[5]

    f32_ptr = base_ptr.as(Pointer(Float32))
    mn_x = f32_ptr[6]
    mn_y = f32_ptr[7]
    mn_z = f32_ptr[8]
    mx_x = f32_ptr[9]
    mx_y = f32_ptr[10]
    mx_z = f32_ptr[11]
    cx = f32_ptr[12]
    cy = f32_ptr[13]
    cz = f32_ptr[14]
    n_scale = f32_ptr[15]

    ar = @blob[roff + 64].to_i32
    ag = @blob[roff + 65].to_i32
    ab = @blob[roff + 66].to_i32
    sw_cnt = @blob[roff + 67].to_i32

    sw_arr = Array(Int32).new(12)
    si = 0
    while si < 12
      sw_arr << @blob[roff + 68 + si].to_i32
      si += 1
    end

    cur = roff + 80
    l0 = read_u16(cur); title = l0 > 0 ? String.new(@blob.to_unsafe + cur + 2, l0) : ""; cur += 2 + l0
    l1 = read_u16(cur); cat = l1 > 0 ? String.new(@blob.to_unsafe + cur + 2, l1) : ""; cur += 2 + l1
    l2 = read_u16(cur); auth = l2 > 0 ? String.new(@blob.to_unsafe + cur + 2, l2) : ""; cur += 2 + l2
    l3 = read_u16(cur); fmt = l3 > 0 ? String.new(@blob.to_unsafe + cur + 2, l3) : ""; cur += 2 + l3
    l4 = read_u16(cur); dims = l4 > 0 ? String.new(@blob.to_unsafe + cur + 2, l4) : ""; cur += 2 + l4
    l5 = read_u16(cur); mats_lbl = l5 > 0 ? String.new(@blob.to_unsafe + cur + 2, l5) : ""; cur += 2 + l5
    l6 = read_u16(cur); cbm_p = l6 > 0 ? String.new(@blob.to_unsafe + cur + 2, l6) : ""

    cbm_kb = (cbm_b + 1023) >> 10
    vram_kb = (vram_blk + 3) >> 2
    sub_lbl = "#{cat}  •  #{auth}"
    poly_lbl = "#{tri_cnt} TRIS • #{v_cnt} VERTS"
    mm_lbl = "#{m_cnt} MESH • #{mat_cnt} MAT • #{tex_cnt} TEX"
    mem_lbl = vram_kb > 0 ? "#{cbm_kb} KB CBM • #{vram_kb} KB TEX" : "#{cbm_kb} KB CBM • 0 KB TEX"
    feat_lbl = build_features_label(fl, mat_cnt)

    ent = ModelEntry.new(
      clamped,
      pad_number(clamped + 1, @count_digits),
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
    @cache_indices[slot] = clamped
    @cache_entries[slot] = ent
    ent
  end

  # Returns the 1-based pack number (`1..pack_count`) containing model `idx`.
  def pack_number_for(idx : Int32) : Int32
    return 1 if @pack_count <= 1
    p = 0
    cur_p = 1
    while p < @pack_count
      if pack_start_at(p) <= idx
        cur_p = p + 1
      else
        break
      end
      p += 1
    end
    cur_p
  end

  # Jumps directly to the first model of the next (`dir > 0`) or previous (`dir < 0`) pack!
  def jump_pack(cur_idx : Int32, dir : Int32) : Int32
    return cur_idx if @pack_count <= 1
    cur_p = pack_number_for(cur_idx) - 1
    next_p = if dir > 0
               (cur_p + 1) % @pack_count
             else
               # If deep inside current pack, jump to start of current pack first; otherwise previous pack
               p_start = pack_start_at(cur_p)
               cur_idx > p_start ? cur_p : ((cur_p - 1 + @pack_count) % @pack_count)
             end
    pack_start_at(next_p)
  end

  # Zero-allocation byte scan across `@blob` to jump to the next model matching `want_fmt` (e.g. "DAE", "STL").
  def next_with_format(cur_idx : Int32, want_fmt : String) : Int32
    wlen = want_fmt.bytesize
    return cur_idx if wlen <= 0 || @model_count <= 1

    step = 1
    while step <= @model_count
      cand = (cur_idx + step) % @model_count
      roff = record_offset(cand)
      cur = roff + 80
      # Skip title, category, author length-prefixed strings without allocating!
      cur += 2 + read_u16(cur)
      cur += 2 + read_u16(cur)
      cur += 2 + read_u16(cur)
      flen = read_u16(cur)
      if flen == wlen
        fstart = cur + 2
        matched = true
        bi = 0
        while bi < wlen
          if @blob[fstart + bi] != want_fmt.byte_at(bi)
            matched = false
            break
          end
          bi += 1
        end
        return cand if matched
      end
      step += 1
    end
    cur_idx
  end
end
