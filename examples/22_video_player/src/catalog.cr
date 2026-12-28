# ==============================================================================
# Runtime Binary DVD Video Catalog (`CVID`) & O(log N) Subtitle Track (`CSUB`)
# ==============================================================================

module TimecodeFmt
  # Formats milliseconds into `"M:SS"` (< 1 hour) or `"H:MM:SS"` (1h+ feature films).
  def self.format_ms(ms : Int32) : String
    sec = ms <= 0 ? 0 : (ms // 1000)
    hrs = sec // 3600
    rem = sec % 3600
    mins = rem // 60
    secs = rem % 60
    ss = secs < 10 ? "0#{secs}" : "#{secs}"
    if hrs > 0
      mm = mins < 10 ? "0#{mins}" : "#{mins}"
      "#{hrs}:#{mm}:#{ss}"
    else
      "#{mins}:#{ss}"
    end
  end

  def self.two_digit(n : Int32) : String
    n < 10 ? "0#{n}" : "#{n}"
  end
end

class VideoChapter
  property index : Int32
  property start_ms : Int32
  property end_ms : Int32
  property time_label : String
  property num_label : String
  property title : String

  def initialize(@index : Int32, @start_ms : Int32, @end_ms : Int32, @time_label : String, @num_label : String, @title : String)
  end
end

class SubtitleTrackMeta
  property index : Int32
  property cue_count : Int32
  property language : String
  property title : String
  property csub_path : String

  def initialize(@index : Int32, @cue_count : Int32, @language : String, @title : String, @csub_path : String)
  end
end

class VideoEntry
  property width : Int32
  property height : Int32
  property fps_num : Int32
  property fps_den : Int32
  property frame_count : Int32
  property total_sectors : Int32
  property duration_ms : Int32
  property duration_label : String
  property aspect_num : Int32
  property aspect_den : Int32
  property audio_channels : Int32
  property audio_sample_rate : Int32
  property keyframe_count : Int32
  property top_r : Int32
  property top_g : Int32
  property top_b : Int32
  property bot_r : Int32
  property bot_g : Int32
  property bot_b : Int32
  property acc_r : Int32
  property acc_g : Int32
  property acc_b : Int32
  property title : String
  property tech_badge : String
  property audio_label : String
  property cvf_path : String
  property poster_path : String
  property chapters : Array(VideoChapter)
  property subtitles : Array(SubtitleTrackMeta)

  def initialize(
    @width : Int32,
    @height : Int32,
    @fps_num : Int32,
    @fps_den : Int32,
    @frame_count : Int32,
    @total_sectors : Int32,
    @duration_ms : Int32,
    @duration_label : String,
    @aspect_num : Int32,
    @aspect_den : Int32,
    @audio_channels : Int32,
    @audio_sample_rate : Int32,
    @keyframe_count : Int32,
    @top_r : Int32, @top_g : Int32, @top_b : Int32,
    @bot_r : Int32, @bot_g : Int32, @bot_b : Int32,
    @acc_r : Int32, @acc_g : Int32, @acc_b : Int32,
    @title : String,
    @tech_badge : String,
    @audio_label : String,
    @cvf_path : String,
    @poster_path : String,
    @chapters : Array(VideoChapter),
    @subtitles : Array(SubtitleTrackMeta),
  )
  end

  def chapter_index_at(ms : Int32) : Int32
    n = @chapters.size
    return 0 if n <= 1
    lo = 0
    hi = n - 1
    best = 0
    while lo <= hi
      mid = (lo + hi) >> 1
      if @chapters[mid].start_ms <= ms
        best = mid
        lo = mid + 1
      else
        hi = mid - 1
      end
    end
    best
  end
end

class VideoCatalog
  getter videos : Array(VideoEntry)

  def initialize(@videos : Array(VideoEntry))
  end

  def self.load(path : String) : VideoCatalog
    fs = FileStream.new(path)
    magic = fs.read_string(4)
    raise "Invalid video catalog magic" if magic != "CVID"

    _ver = fs.read_u16
    vid_count = fs.read_u16
    _flags = fs.read_u16
    _res = fs.read_u16

    videos = Array(VideoEntry).new(vid_count)
    vi = 0
    while vi < vid_count
      w = fs.read_u16
      h = fs.read_u16
      fnum = fs.read_i32
      fden = fs.read_i32
      fcnt = fs.read_i32
      tsecs = fs.read_i32
      dur_ms = fs.read_i32
      anum = fs.read_u8
      aden = fs.read_u8
      ach = fs.read_u8
      sub_cnt = fs.read_u8
      asr = fs.read_i32
      chap_cnt = fs.read_u16
      kf_cnt = fs.read_i32

      top_r = fs.read_u8; top_g = fs.read_u8; top_b = fs.read_u8
      bot_r = fs.read_u8; bot_g = fs.read_u8; bot_b = fs.read_u8
      acc_r = fs.read_u8; acc_g = fs.read_u8; acc_b = fs.read_u8
      _pad = fs.read_u8

      title = fs.read_string(fs.read_u16)
      tech_badge = fs.read_string(fs.read_u16)
      aud_lbl = fs.read_string(fs.read_u16)
      cvf_p = fs.read_string(fs.read_u16)
      poster_p = fs.read_string(fs.read_u16)

      chapters = Array(VideoChapter).new(chap_cnt)
      ci = 0
      while ci < chap_cnt
        s_ms = fs.read_i32
        e_ms = fs.read_i32
        ctitle = fs.read_string(fs.read_u16)
        chapters << VideoChapter.new(
          ci + 1,
          s_ms,
          e_ms,
          TimecodeFmt.format_ms(s_ms),
          TimecodeFmt.two_digit(ci + 1),
          ctitle
        )
        ci += 1
      end

      subs = Array(SubtitleTrackMeta).new(sub_cnt)
      si = 0
      while si < sub_cnt
        ccnt = fs.read_i32
        slang = fs.read_string(fs.read_u16)
        stitle = fs.read_string(fs.read_u16)
        spath = fs.read_string(fs.read_u16)
        subs << SubtitleTrackMeta.new(si, ccnt, slang, stitle, spath)
        si += 1
      end

      videos << VideoEntry.new(
        w, h, fnum, fden, fcnt, tsecs, dur_ms,
        TimecodeFmt.format_ms(dur_ms),
        anum, aden, ach, asr, kf_cnt,
        top_r, top_g, top_b,
        bot_r, bot_g, bot_b,
        acc_r, acc_g, acc_b,
        title, tech_badge, aud_lbl, cvf_p, poster_p,
        chapters, subs
      )
      vi += 1
    end

    fs.close
    VideoCatalog.new(videos)
  end
end

# Zero-per-frame-allocation O(log N) binary `.csub` subtitle cue presenter.
# Only allocates `@line1` / `@line2` strings when the active cue index actually changes!
class ActiveSubtitlePlayer
  getter loaded : Bool
  getter track_title : String
  getter cue_count : Int32
  getter line1 : String
  getter line2 : String
  getter has_active_cue : Bool

  @buf : Bytes
  @pool_base : Int32
  @cached_cue_idx : Int32
  @cached_start_ms : Int32
  @cached_end_ms : Int32

  def initialize
    @loaded = false
    @track_title = "Off"
    @cue_count = 0
    @line1 = ""
    @line2 = ""
    @has_active_cue = false
    @buf = Bytes.new(0)
    @pool_base = 16
    @cached_cue_idx = -2
    @cached_start_ms = -1
    @cached_end_ms = -1
  end

  def unload : Nil
    if @buf.size > 0
      GC.free(@buf.to_unsafe.as(Void*))
      @buf = Bytes.new(0)
    end
    @loaded = false
    @track_title = "Off"
    @cue_count = 0
    @line1 = ""
    @line2 = ""
    @has_active_cue = false
    @cached_cue_idx = -2
    @cached_start_ms = -1
    @cached_end_ms = -1
    nil
  end

  def u16_at(off : Int32) : Int32
    @buf[off].to_i32 | (@buf[off + 1].to_i32 << 8)
  end

  def i32_at(off : Int32) : Int32
    @buf[off].to_i32 | (@buf[off + 1].to_i32 << 8) | (@buf[off + 2].to_i32 << 16) | (@buf[off + 3].to_i32 << 24)
  end

  def load_track(meta : SubtitleTrackMeta) : Bool
    unload
    fsize = File.size(meta.csub_path)
    return false if fsize <= 16 || fsize > 2_097_152
    @buf = Bytes.new(fsize)
    got = File.read_at(meta.csub_path, 0, @buf, fsize)
    if got < 16 || !(@buf[0] == 67_u8 && @buf[1] == 83_u8 && @buf[2] == 85_u8 && @buf[3] == 66_u8)
      unload
      return false
    end

    tlen = u16_at(6)
    @cue_count = i32_at(8)
    @pool_base = 16 + (@cue_count << 4)
    if @cue_count <= 0 || @pool_base > got
      unload
      return false
    end

    # Prefer the embedded CSUB track title metadata if present, else catalog metadata title
    if tlen > 0 && (@pool_base + tlen) <= got
      @track_title = String.new(@buf.to_unsafe + @pool_base, tlen)
    else
      @track_title = meta.title
    end
    @loaded = true
    true
  end

  def update_time(ms : Int32) : Bool
    unless @loaded && @cue_count > 0
      @has_active_cue = false
      return false
    end

    # Fast-path: still inside the exact same active cue window (0 allocations!)
    if @cached_cue_idx >= 0 && ms >= @cached_start_ms && ms <= @cached_end_ms
      @has_active_cue = true
      return true
    end

    # Binary search rightmost cue with start_ms <= ms
    lo = 0
    hi = @cue_count - 1
    cand = -1
    while lo <= hi
      mid = (lo + hi) >> 1
      s_ms = i32_at(16 + (mid << 4))
      if s_ms <= ms
        cand = mid
        lo = mid + 1
      else
        hi = mid - 1
      end
    end

    if cand >= 0
      idx = cand
      while idx >= 0 && idx >= cand - 2
        e_off = 16 + (idx << 4)
        s_ms = i32_at(e_off)
        e_ms = i32_at(e_off + 4)
        if ms >= s_ms && ms <= e_ms
          if idx != @cached_cue_idx
            toff = i32_at(e_off + 8)
            tlen = u16_at(e_off + 12)
            if tlen > 0 && (@pool_base + toff + tlen) <= @buf.size
              decode_cue_lines(@pool_base + toff, tlen)
            else
              @line1 = ""
              @line2 = ""
            end
            @cached_cue_idx = idx
            @cached_start_ms = s_ms
            @cached_end_ms = e_ms
          end
          @has_active_cue = !@line1.empty?
          return @has_active_cue
        end
        idx -= 1
      end
    end

    @cached_cue_idx = -1
    @has_active_cue = false
    false
  end

  private def decode_cue_lines(abs_off : Int32, byte_len : Int32) : Nil
    nl_rel = -1
    i = 0
    while i < byte_len
      if @buf[abs_off + i] == 10_u8
        nl_rel = i
        break
      end
      i += 1
    end

    if nl_rel >= 0
      @line1 = nl_rel > 0 ? String.new(@buf.to_unsafe + abs_off, nl_rel) : ""
      rem = byte_len - nl_rel - 1
      @line2 = rem > 0 ? String.new(@buf.to_unsafe + abs_off + nl_rel + 1, rem) : ""
    else
      @line1 = String.new(@buf.to_unsafe + abs_off, byte_len)
      @line2 = ""
    end
    nil
  end
end
