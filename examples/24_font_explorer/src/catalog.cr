# ==============================================================================
# Zero-GC Atomic Slab Multi-Format Font Catalog (`CFNT` v1) for `24_font_explorer`
# ==============================================================================
# Stores the entire disc font index (hundreds or thousands of typefaces) inside ONE
# atomic `FLAG_NO_SCAN` `Bytes` slab in EE RDRAM, lazily decoding `FontCatalogEntry`
# records via an O(1) 4-byte-aligned offset table and 16-slot direct-mapped cache.

class FontCatalogEntry
  property index : Int32
  property num_label : String
  property baked_size : Int32
  property line_height : Int32
  property base_px : Int32
  property native_px : Int32
  property page_count : Int32
  property atlas_w : Int32
  property atlas_h : Int32
  property flags : Int32
  property baked_glyphs : Int32
  property source_chars : Int32
  property cbf_bytes : Int32
  property vram_blocks : Int32
  property acc_r : Int32
  property acc_g : Int32
  property acc_b : Int32
  property title : String
  property subfamily : String
  property category : String
  property license_tag : String
  property format_tag : String
  property cbf_path : String
  property kind_label : String
  property metrics_label : String
  property atlas_label : String
  property scripts_label : String
  property subtitle_label : String

  def initialize(
    @index : Int32,
    @num_label : String,
    @baked_size : Int32,
    @line_height : Int32,
    @base_px : Int32,
    @native_px : Int32,
    @page_count : Int32,
    @atlas_w : Int32,
    @atlas_h : Int32,
    @flags : Int32,
    @baked_glyphs : Int32,
    @source_chars : Int32,
    @cbf_bytes : Int32,
    @vram_blocks : Int32,
    @acc_r : Int32,
    @acc_g : Int32,
    @acc_b : Int32,
    @title : String,
    @subfamily : String,
    @category : String,
    @license_tag : String,
    @format_tag : String,
    @cbf_path : String,
    @kind_label : String,
    @metrics_label : String,
    @atlas_label : String,
    @scripts_label : String,
    @subtitle_label : String,
  )
  end

  def pixel_or_bitmap? : Bool
    (@flags & 0x0001) != 0
  end

  def true_bitmap? : Bool
    (@flags & 0x0002) != 0
  end

  def cff_outline? : Bool
    (@flags & 0x0004) != 0
  end

  def woff_wrapped? : Bool
    (@flags & 0x0008) != 0
  end

  def has_latin_ext? : Bool
    (@flags & 0x0010) != 0
  end

  def has_cyrillic? : Bool
    (@flags & 0x0020) != 0
  end

  def has_greek? : Bool
    (@flags & 0x0040) != 0
  end

  def has_kana? : Bool
    (@flags & 0x0080) != 0
  end

  def has_cjk? : Bool
    (@flags & 0x0100) != 0
  end

  def has_hangul? : Bool
    (@flags & 0x0200) != 0
  end

  def has_symbols? : Bool
    (@flags & 0x0400) != 0
  end

  def has_unicode_scripts? : Bool
    (@flags & 0x07F0) != 0
  end
end

class FontCatalog
  getter font_count : Int32
  getter pack_count : Int32
  getter unicode_font_count : Int32
  getter total_baked_glyphs : Int32
  getter count_digits : Int32
  getter count_label : String
  @blob : Bytes
  @cache_entries : Array(FontCatalogEntry?)
  @cache_indices : Array(Int32)

  def initialize(
    @blob : Bytes,
    @font_count : Int32,
    @pack_count : Int32,
    @unicode_font_count : Int32,
    @total_baked_glyphs : Int32,
  )
    @count_digits = if @font_count >= 1000
                      4
                    elsif @font_count >= 100
                      3
                    else
                      2
                    end
    @count_label = pad_number(@font_count, @count_digits)
    @cache_entries = Array(FontCatalogEntry?).new(16, nil)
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
    else
      if n < 10
        "000#{n}"
      elsif n < 100
        "00#{n}"
      elsif n < 1000
        "0#{n}"
      else
        "#{n}"
      end
    end
  end

  def self.load(path : String) : FontCatalog
    sz = File.size(path)
    raise "Font catalog missing" if sz < 16
    blob = Bytes.new(sz)
    fs = FileStream.new(path)
    fs.read_slice(blob, sz)
    fs.close

    if blob[0] != 67_u8 || blob[1] != 70_u8 || blob[2] != 78_u8 || blob[3] != 84_u8
      raise "Invalid CFNT catalog magic"
    end

    ver = blob[4].to_i32 | (blob[5].to_i32 << 8)
    raise "Unsupported CFNT version" if ver != 1

    f_cnt = blob[6].to_i32 | (blob[7].to_i32 << 8)
    p_cnt = blob[8].to_i32 | (blob[9].to_i32 << 8)
    u_cnt = blob[10].to_i32 | (blob[11].to_i32 << 8)
    tot_g = (blob.to_unsafe + 12).as(Pointer(Int32))[0]

    FontCatalog.new(blob, f_cnt, p_cnt, u_cnt, tot_g)
  end

  private def record_offset(idx : Int32) : Int32
    (@blob.to_unsafe + 16 + (idx << 2)).as(Pointer(Int32))[0]
  end

  private def pack_start_at(p_idx : Int32) : Int32
    off = 16 + (@font_count << 2) + (p_idx << 1)
    @blob[off].to_i32 | (@blob[off + 1].to_i32 << 8)
  end

  private def read_u16(off : Int32) : Int32
    @blob[off].to_i32 | (@blob[off + 1].to_i32 << 8)
  end

  private def build_kind_label(fl : Int32, native_px : Int32, baked_sz : Int32) : String
    if (fl & 0x0002) != 0
      "BITMAP 1:1 (#{baked_sz}PX)"
    elsif (fl & 0x0001) != 0
      px = native_px > 0 ? native_px : baked_sz
      (fl & 0x0004) != 0 ? "PIXEL CFF 1:1 (#{px}PX)" : "PIXEL GRID 1:1 (#{px}PX)"
    elsif (fl & 0x0004) != 0
      "POSTSCRIPT CFF AA (#{baked_sz}PX)"
    else
      "TRUETYPE VECTOR AA (#{baked_sz}PX)"
    end
  end

  private def build_scripts_label(fl : Int32) : String
    has_lat = (fl & 0x0010) != 0
    has_cyr = (fl & 0x0020) != 0
    has_grk = (fl & 0x0040) != 0
    has_ja = (fl & 0x0080) != 0
    has_cjk = (fl & 0x0100) != 0
    has_ko = (fl & 0x0200) != 0
    has_sym = (fl & 0x0400) != 0

    if (fl & 0x07F0) == 0
      return "ASCII"
    end

    s = "ASCII"
    s = "#{s}+LAT" if has_lat
    s = "#{s}+CYR" if has_cyr
    s = "#{s}+GRK" if has_grk
    s = "#{s}+JA" if has_ja
    s = "#{s}+CJK" if has_cjk
    s = "#{s}+KO" if has_ko
    s = "#{s}+SYM" if has_sym && !has_cjk && !has_ko
    s
  end

  def entry_at(idx : Int32) : FontCatalogEntry
    clamped = idx.clamp(0, @font_count - 1)
    slot = clamped & 15
    if @cache_indices[slot] == clamped
      if hit = @cache_entries[slot]
        return hit
      end
    end

    roff = record_offset(clamped)
    base_ptr = @blob.to_unsafe + roff

    b_sz = read_u16(roff)
    lh = read_u16(roff + 2)
    base_p = read_u16(roff + 4)
    nat_p = read_u16(roff + 6)
    pg_cnt = read_u16(roff + 8)
    aw = read_u16(roff + 10)
    ah = read_u16(roff + 12)
    fl = read_u16(roff + 14)

    i32_ptr = base_ptr.as(Pointer(Int32))
    b_glyphs = i32_ptr[4]
    s_chars = i32_ptr[5]
    cbf_b = i32_ptr[6]
    vram_blk = i32_ptr[7]

    ar = @blob[roff + 32].to_i32
    ag = @blob[roff + 33].to_i32
    ab = @blob[roff + 34].to_i32

    cur = roff + 36
    l0 = read_u16(cur); title = l0 > 0 ? String.new(@blob.to_unsafe + cur + 2, l0) : ""; cur += 2 + l0
    l1 = read_u16(cur); subf = l1 > 0 ? String.new(@blob.to_unsafe + cur + 2, l1) : ""; cur += 2 + l1
    l2 = read_u16(cur); cat = l2 > 0 ? String.new(@blob.to_unsafe + cur + 2, l2) : ""; cur += 2 + l2
    l3 = read_u16(cur); lic = l3 > 0 ? String.new(@blob.to_unsafe + cur + 2, l3) : ""; cur += 2 + l3
    l4 = read_u16(cur); fmt = l4 > 0 ? String.new(@blob.to_unsafe + cur + 2, l4) : ""; cur += 2 + l4
    l5 = read_u16(cur); cbf_p = l5 > 0 ? String.new(@blob.to_unsafe + cur + 2, l5) : ""

    cbf_kb = (cbf_b + 1023) >> 10
    vram_kb = (vram_blk + 3) >> 2
    kind_lbl = build_kind_label(fl, nat_p, b_sz)
    met_lbl = "SZ #{b_sz}PX • LH #{lh}PX • BASE #{base_p}PX • #{b_glyphs}/#{s_chars} GLYPHS"
    atl_lbl = "#{aw}x#{ah}x#{pg_cnt} PSMT8 • #{cbf_kb}KB CBF • #{vram_kb}KB VRAM"
    scr_lbl = build_scripts_label(fl)
    sub_lbl = subf.bytesize > 0 ? "#{cat}  •  #{subf}  •  #{lic}" : "#{cat}  •  #{lic}"

    ent = FontCatalogEntry.new(
      clamped,
      pad_number(clamped + 1, @count_digits),
      b_sz, lh, base_p, nat_p,
      pg_cnt, aw, ah, fl,
      b_glyphs, s_chars, cbf_b, vram_blk,
      ar, ag, ab,
      title, subf, cat, lic, fmt, cbf_p,
      kind_lbl, met_lbl, atl_lbl, scr_lbl, sub_lbl
    )
    @cache_indices[slot] = clamped
    @cache_entries[slot] = ent
    ent
  end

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

  def jump_pack(cur_idx : Int32, dir : Int32) : Int32
    return cur_idx if @pack_count <= 1
    cur_p = pack_number_for(cur_idx) - 1
    next_p = if dir > 0
               (cur_p + 1) % @pack_count
             else
               p_start = pack_start_at(cur_p)
               cur_idx > p_start ? cur_p : ((cur_p - 1 + @pack_count) % @pack_count)
             end
    pack_start_at(next_p)
  end

  # Zero-allocation byte scan across `@blob` to jump to the next font matching `want_fmt` (e.g. "OTF-CFF", "WOFF", "FNT", "JSON", "PNG").
  def next_with_format(cur_idx : Int32, want_fmt : String) : Int32
    wlen = want_fmt.bytesize
    return cur_idx if wlen <= 0 || @font_count <= 1

    step = 1
    while step <= @font_count
      cand = (cur_idx + step) % @font_count
      roff = record_offset(cand)
      cur = roff + 36
      cur += 2 + read_u16(cur) # title
      cur += 2 + read_u16(cur) # subfamily
      cur += 2 + read_u16(cur) # category
      cur += 2 + read_u16(cur) # license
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

  # Zero-allocation flag scan to jump to the next font matching a flag bitmask (`mask`, e.g. `0x07E0` for Cyrillic/Greek/CJK/Hangul, or `0x0002` for true bitmap).
  def next_with_flag(cur_idx : Int32, mask : Int32, dir : Int32 = 1) : Int32
    return cur_idx if @font_count <= 1
    step = 1
    while step <= @font_count
      cand = dir >= 0 ? ((cur_idx + step) % @font_count) : ((cur_idx - step + @font_count * 2) % @font_count)
      roff = record_offset(cand)
      fl = read_u16(roff + 14)
      return cand if (fl & mask) != 0
      step += 1
    end
    cur_idx
  end
end
