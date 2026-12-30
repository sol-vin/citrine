# ==============================================================================
# Runtime Binary Music Catalog (`CLIB`) & 2-Slot LRU Thumbnail Atlas Loader
# ==============================================================================

class MusicTrack
  property track_number : Int32
  property channels : Int32
  property sample_rate : Int32
  property duration_sec : Int32
  property duration_label : String
  property num_label : String
  property title : String
  property artist : String
  property cas_path : String

  def initialize(
    @track_number : Int32,
    @channels : Int32,
    @sample_rate : Int32,
    @duration_sec : Int32,
    @duration_label : String,
    @num_label : String,
    @title : String,
    @artist : String,
    @cas_path : String,
  )
  end
end

class MusicAlbum
  property title : String
  property artist : String
  property cover_path : String
  property thumb_page : Int32
  property thumb_cell : Int32
  property top_r : Int32
  property top_g : Int32
  property top_b : Int32
  property bot_r : Int32
  property bot_g : Int32
  property bot_b : Int32
  property acc_r : Int32
  property acc_g : Int32
  property acc_b : Int32
  property total_duration_sec : Int32
  property total_duration_label : String
  property stats_label : String
  property subtitle_label : String
  property tracks : Array(MusicTrack)

  def initialize(
    @title : String,
    @artist : String,
    @cover_path : String,
    @thumb_page : Int32,
    @thumb_cell : Int32,
    @top_r : Int32,
    @top_g : Int32,
    @top_b : Int32,
    @bot_r : Int32,
    @bot_g : Int32,
    @bot_b : Int32,
    @acc_r : Int32,
    @acc_g : Int32,
    @acc_b : Int32,
    @total_duration_sec : Int32,
    @total_duration_label : String,
    @stats_label : String,
    @subtitle_label : String,
    @tracks : Array(MusicTrack),
  )
  end
end

module TimeFmt
  # Formats seconds into `"M:SS"` (< 1 hour) or `"H:MM:SS"` (1h+ / 6-hour epics).
  def self.format(sec : Int32) : String
    s = sec < 0 ? 0 : sec
    hrs = s // 3600
    rem = s % 3600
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

class MusicLibrary
  getter albums : Array(MusicAlbum)
  getter total_tracks : Int32
  getter thumb_page_count : Int32

  def initialize(@albums : Array(MusicAlbum), @total_tracks : Int32, @thumb_page_count : Int32)
  end

  def self.load(path : String) : MusicLibrary
    fs = FileStream.new(path)
    magic = fs.read_string(4)
    raise "Invalid library.bin magic" if magic != "CLIB"

    _ver = fs.read_u16
    alb_count = fs.read_u16
    tot_tracks = fs.read_i32
    thumb_pages = fs.read_u16
    _flags = fs.read_u16

    albums = Array(MusicAlbum).new(alb_count)
    ai = 0
    while ai < alb_count
      t_count = fs.read_u16
      t_page = fs.read_u16
      t_cell = fs.read_u16
      top_r = fs.read_u8
      top_g = fs.read_u8
      top_b = fs.read_u8
      bot_r = fs.read_u8
      bot_g = fs.read_u8
      bot_b = fs.read_u8
      acc_r = fs.read_u8
      acc_g = fs.read_u8
      acc_b = fs.read_u8
      _pad = fs.read_u8
      tot_dur = fs.read_i32

      a_title = fs.read_string(fs.read_u16)
      a_artist = fs.read_string(fs.read_u16)
      a_cover = fs.read_string(fs.read_u16)

      tracks = Array(MusicTrack).new(t_count)
      ti = 0
      while ti < t_count
        t_num = fs.read_u16
        t_ch = fs.read_u8
        _t_fl = fs.read_u8
        t_sr = fs.read_i32
        t_dur = fs.read_i32
        t_dur = 1 if t_dur <= 0
        t_title = fs.read_string(fs.read_u16)
        t_artist = fs.read_string(fs.read_u16)
        t_cas = fs.read_string(fs.read_u16)

        tracks << MusicTrack.new(
          t_num,
          t_ch,
          t_sr,
          t_dur,
          TimeFmt.format(t_dur),
          TimeFmt.two_digit(ti + 1),
          t_title,
          t_artist,
          t_cas
        )
        ti += 1
      end

      tot_lbl = TimeFmt.format(tot_dur)
      t_word = t_count == 1 ? "1 song" : "#{t_count} songs"
      t_word_up = t_count == 1 ? "1 SONG" : "#{t_count} SONGS"
      stats_lbl = "#{t_word_up} • #{tot_lbl}"
      sub_lbl = "#{a_artist}  •  #{t_word}  •  #{tot_lbl}"

      albums << MusicAlbum.new(
        a_title,
        a_artist,
        a_cover,
        t_page,
        t_cell,
        top_r, top_g, top_b,
        bot_r, bot_g, bot_b,
        acc_r, acc_g, acc_b,
        tot_dur,
        tot_lbl,
        stats_lbl,
        sub_lbl,
        tracks
      )
      ai += 1
    end

    fs.close
    MusicLibrary.new(albums, tot_tracks, thumb_pages)
  end
end

# Strict 2-slot LRU GS VRAM cache for 256x256 PSMT8 4x4 album thumbnail sheets (max 520 GS blocks = 130 KB total).
class ThumbSheetCache
  @page_a : Int32
  @handle_a : Int32
  @w_a : Int32
  @h_a : Int32
  @tick_a : Int32
  @page_b : Int32
  @handle_b : Int32
  @w_b : Int32
  @h_b : Int32
  @tick_b : Int32
  @clock : Int32

  def initialize
    @page_a = -1
    @handle_a = 0
    @w_a = 256
    @h_a = 256
    @tick_a = 0
    @page_b = -1
    @handle_b = 0
    @w_b = 256
    @h_b = 256
    @tick_b = 0
    @clock = 1
  end

  private def sheet_path(page : Int32) : String
    page < 10 ? "albums/thumbs_p0#{page}.cbt" : "albums/thumbs_p#{page}.cbt"
  end

  def draw_thumb(page : Int32, cell : Int32, dx : Int32, dy : Int32, dw : Int32, dh : Int32, tint : Color) : Nil
    @clock += 1
    th = 0
    tw = 256
    tht = 256

    if @page_a == page && @handle_a > 0
      @tick_a = @clock
      th = @handle_a
      tw = @w_a
      tht = @h_a
    elsif @page_b == page && @handle_b > 0
      @tick_b = @clock
      th = @handle_b
      tw = @w_b
      tht = @h_b
    else
      path = sheet_path(page)
      if @tick_a <= @tick_b
        Citrine.unload_texture(@handle_a) if @handle_a > 0
        @handle_a = Citrine.load_texture(path)
        @w_a = @handle_a > 0 ? Citrine.texture_query(@handle_a, 1) : 256
        @h_a = @handle_a > 0 ? Citrine.texture_query(@handle_a, 2) : 256
        @page_a = page
        @tick_a = @clock
        th = @handle_a
        tw = @w_a
        tht = @h_a
      else
        Citrine.unload_texture(@handle_b) if @handle_b > 0
        @handle_b = Citrine.load_texture(path)
        @w_b = @handle_b > 0 ? Citrine.texture_query(@handle_b, 1) : 256
        @h_b = @handle_b > 0 ? Citrine.texture_query(@handle_b, 2) : 256
        @page_b = page
        @tick_b = @clock
        th = @handle_b
        tw = @w_b
        tht = @h_b
      end
    end

    return if th <= 0
    cw = tw > 0 ? (tw // 4) : 64
    ch = tht > 0 ? (tht // 4) : 64
    sx = (cell % 4) * cw
    sy = (cell // 4) * ch
    Citrine.draw_texture_pro(th, sx, sy, cw, ch, dx, dy, dw, dh, 0.0_f32, 0, 0, tint, 0)
  end

  def unload_all : Nil
    if @handle_a > 0
      Citrine.unload_texture(@handle_a)
      @handle_a = 0
      @page_a = -1
    end
    if @handle_b > 0
      Citrine.unload_texture(@handle_b)
      @handle_b = 0
      @page_b = -1
    end
  end
end
