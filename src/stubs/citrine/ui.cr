# Citrine Immediate-Mode GUI Framework for PlayStation 2
# Modular engine abstraction - require "citrine/ui"

module Citrine
  module UI
    @@focus_id : Int32 = 0
    @@item_count : Int32 = 0

    PANEL_BG     = Color.new(24_u8, 28_u8, 38_u8, 235_u8)
    PANEL_BORDER = Color.new(70_u8, 84_u8, 110_u8, 255_u8)
    PANEL_HDR    = Color.new(38_u8, 46_u8, 64_u8, 255_u8)
    FOCUS_BORDER = Color.new(0_u8, 220_u8, 255_u8, 255_u8)
    BTN_FOCUSED  = Color.new(64_u8, 112_u8, 196_u8, 255_u8)
    BTN_IDLE     = Color.new(44_u8, 52_u8, 68_u8, 255_u8)
    TROUGH_BG    = Color.new(32_u8, 38_u8, 50_u8, 255_u8)
    BAR_FOCUSED  = Color.new(88_u8, 172_u8, 250_u8, 255_u8)
    BAR_IDLE     = Color.new(58_u8, 102_u8, 164_u8, 255_u8)
    CHECK_ON     = Color.new(46_u8, 214_u8, 118_u8, 255_u8)
    LABEL_TEXT   = Color.new(225_u8, 232_u8, 244_u8, 255_u8)
    VALUE_TEXT   = Color.new(255_u8, 220_u8, 64_u8, 255_u8)

    def self.focus_id : Int32
      @@focus_id
    end

    def self.focus_id=(id : Int32)
      @@focus_id = id < 0 ? 0 : id
    end

    def self.item_count : Int32
      @@item_count
    end

    def self.navigate_next(total : Int32 = @@item_count) : Int32
      return 0 if total <= 0
      @@focus_id = (@@focus_id + 1) % total
      @@focus_id
    end

    def self.navigate_prev(total : Int32 = @@item_count) : Int32
      return 0 if total <= 0
      @@focus_id = (@@focus_id + total - 1) % total
      @@focus_id
    end

    def self.scope(&block : self.class -> Nil)
      @@item_count = 0
      yield self
    end

    def self.panel(x : Int32, y : Int32, w : Int32, h : Int32, title : String = "")
      Citrine.draw_rectangle(x, y, w, h, PANEL_BG)
      Citrine.draw_rectangle_lines(x, y, w, h, PANEL_BORDER)

      if !title.empty?
        Citrine.draw_rectangle(x + 2, y + 2, w - 4, 24, PANEL_HDR)
        Citrine.draw_text(title, x + 10, y + 6, 14, Color::White)
      end
    end

    def self.button(text : String, x : Int32, y : Int32, w : Int32 = 140, h : Int32 = 28) : Bool
      this_id = @@item_count
      @@item_count += 1
      is_focused = (@@focus_id == this_id)

      Citrine.draw_rectangle(x, y, w, h, is_focused ? BTN_FOCUSED : BTN_IDLE)
      Citrine.draw_rectangle_lines(x, y, w, h, is_focused ? FOCUS_BORDER : PANEL_BORDER)
      Citrine.draw_text(text, x + 10, y + 7, 12, Color::White)

      is_focused && Citrine.player(0).button_pressed?(Button::Cross)
    end

    def self.label(text : String, x : Int32, y : Int32, size : Int32 = 14)
      Citrine.draw_text(text, x, y, size, LABEL_TEXT)
    end

    def self.slider_float(label : String, val : Float32, min_val : Float32, max_val : Float32,
                          x : Int32, y : Int32, w : Int32 = 140) : Float32
      this_id = @@item_count
      @@item_count += 1
      is_focused = (@@focus_id == this_id)

      span = max_val - min_val
      pct = span > 0.0_f32 ? ((val - min_val) / span) : 0.0_f32
      pct = 0.0_f32 if pct < 0.0_f32
      pct = 1.0_f32 if pct > 1.0_f32

      Citrine.draw_text(label, x, y, 10, is_focused ? FOCUS_BORDER : LABEL_TEXT)
      pct_int = (pct * 100.0_f32).round.to_i
      Citrine.draw_text("#{pct_int}%", x + w + 10, y + 12, 10, VALUE_TEXT)

      Citrine.draw_rectangle(x, y + 14, w, 10, TROUGH_BG)
      fill_w = (w.to_f32 * pct).to_i32
      Citrine.draw_rectangle(x, y + 14, fill_w, 10, is_focused ? BAR_FOCUSED : BAR_IDLE)
      Citrine.draw_rectangle_lines(x - 1, y + 13, w + 2, 12, is_focused ? FOCUS_BORDER : PANEL_BORDER)

      new_val = val
      if is_focused
        pad = Citrine.player(0)
        step = span * 0.02_f32
        if pad.button_down?(Button::Left)
          new_val -= step
        elsif pad.button_down?(Button::Right)
          new_val += step
        end
      end

      new_val = min_val if new_val < min_val
      new_val = max_val if new_val > max_val
      new_val
    end

    def self.slider_int(label : String, val : Int32, min_val : Int32, max_val : Int32,
                        x : Int32, y : Int32, w : Int32 = 140) : Int32
      this_id = @@item_count
      @@item_count += 1
      is_focused = (@@focus_id == this_id)

      span = max_val - min_val
      pct = span > 0 ? ((val - min_val).to_f32 / span.to_f32) : 0.0_f32
      pct = 0.0_f32 if pct < 0.0_f32
      pct = 1.0_f32 if pct > 1.0_f32

      Citrine.draw_text(label, x, y, 10, is_focused ? FOCUS_BORDER : LABEL_TEXT)
      Citrine.draw_text("#{val} / #{max_val}", x + w + 10, y + 12, 10, VALUE_TEXT)

      Citrine.draw_rectangle(x, y + 14, w, 10, TROUGH_BG)
      fill_w = (w.to_f32 * pct).to_i32
      Citrine.draw_rectangle(x, y + 14, fill_w, 10, is_focused ? BAR_FOCUSED : BAR_IDLE)
      Citrine.draw_rectangle_lines(x - 1, y + 13, w + 2, 12, is_focused ? FOCUS_BORDER : PANEL_BORDER)

      new_val = val
      if is_focused
        pad = Citrine.player(0)
        if pad.button_pressed?(Button::Left)
          new_val -= 1
        elsif pad.button_pressed?(Button::Right)
          new_val += 1
        end
      end

      new_val = min_val if new_val < min_val
      new_val = max_val if new_val > max_val
      new_val
    end

    def self.checkbox(label : String, checked : Bool, x : Int32, y : Int32) : Bool
      this_id = @@item_count
      @@item_count += 1
      is_focused = (@@focus_id == this_id)

      Citrine.draw_rectangle(x, y, 18, 18, TROUGH_BG)
      Citrine.draw_rectangle_lines(x, y, 18, 18, is_focused ? FOCUS_BORDER : PANEL_BORDER)

      if checked
        Citrine.draw_rectangle(x + 4, y + 4, 10, 10, CHECK_ON)
      end

      Citrine.draw_text(label, x + 26, y + 4, 12, is_focused ? FOCUS_BORDER : LABEL_TEXT)

      if is_focused && Citrine.player(0).button_pressed?(Button::Cross)
        !checked
      else
        checked
      end
    end

    def self.progress_bar(val : Float32, max_val : Float32, x : Int32, y : Int32,
                          w : Int32 = 160, h : Int32 = 18)
      Citrine.draw_rectangle(x, y, w, h, TROUGH_BG)
      Citrine.draw_rectangle_lines(x, y, w, h, PANEL_BORDER)
      pct = max_val > 0.0_f32 ? (val / max_val) : 0.0_f32
      pct = 0.0_f32 if pct < 0.0_f32
      pct = 1.0_f32 if pct > 1.0_f32

      fill_w = ((w - 2).to_f32 * pct).to_i32
      fill_w = 0 if fill_w < 0
      fill_col = if pct > 0.5_f32
                   Color.new(46_u8, 204_u8, 113_u8, 255_u8)
                 elsif pct > 0.25_f32
                   Color.new(241_u8, 196_u8, 15_u8, 255_u8)
                 else
                   Color.new(231_u8, 76_u8, 60_u8, 255_u8)
                 end

      if fill_w > 0
        Citrine.draw_rectangle(x + 1, y + 1, fill_w, h - 2, fill_col)
      end
    end

    # Unified D-Pad + Left Analog Stick discrete menu navigation helper with auto-repeat cooldown.
    class Nav
      getter dx : Int32
      getter dy : Int32
      property repeat_delay : Float32
      property stick_threshold : Float32
      @cooldown : Float32

      def initialize(@repeat_delay : Float32 = 0.18_f32, @stick_threshold : Float32 = 0.55_f32)
        @dx = 0
        @dy = 0
        @cooldown = 0.0_f32
      end

      def reset! : Nil
        @dx = 0
        @dy = 0
        @cooldown = 0.0_f32
        nil
      end

      # Polls D-Pad rising edges and Left-Stick deflection (Port 0 & Port 1).
      # Returns `true` on frames where a discrete step `(@dx, @dy)` occurred.
      def poll(dt : Float32) : Bool
        @dx = 0
        @dy = 0
        @cooldown -= dt if @cooldown > 0.0_f32

        up_edge = Citrine.button_pressed?(0, Button::Up) || Citrine.button_pressed?(1, Button::Up)
        dn_edge = Citrine.button_pressed?(0, Button::Down) || Citrine.button_pressed?(1, Button::Down)
        lt_edge = Citrine.button_pressed?(0, Button::Left) || Citrine.button_pressed?(1, Button::Left)
        rt_edge = Citrine.button_pressed?(0, Button::Right) || Citrine.button_pressed?(1, Button::Right)

        if up_edge
          @dy = -1
        elsif dn_edge
          @dy = 1
        end
        if lt_edge
          @dx = -1
        elsif rt_edge
          @dx = 1
        end

        if @dx != 0 || @dy != 0
          @cooldown = @repeat_delay
          return true
        end

        lx0 = Citrine.get_analog(0, 0)
        lx1 = Citrine.get_analog(1, 0)
        ly0 = Citrine.get_analog(0, 1)
        ly1 = Citrine.get_analog(1, 1)
        lx = lx0.abs >= lx1.abs ? lx0 : lx1
        ly = ly0.abs >= ly1.abs ? ly0 : ly1

        up_hold = Citrine.button_down?(0, Button::Up) || Citrine.button_down?(1, Button::Up) || ly < -@stick_threshold
        dn_hold = Citrine.button_down?(0, Button::Down) || Citrine.button_down?(1, Button::Down) || ly > @stick_threshold
        lt_hold = Citrine.button_down?(0, Button::Left) || Citrine.button_down?(1, Button::Left) || lx < -@stick_threshold
        rt_hold = Citrine.button_down?(0, Button::Right) || Citrine.button_down?(1, Button::Right) || lx > @stick_threshold

        if !up_hold && !dn_hold && !lt_hold && !rt_hold
          @cooldown = 0.0_f32
          return false
        end

        if @cooldown <= 0.0_f32
          if up_hold
            @dy = -1
          elsif dn_hold
            @dy = 1
          elsif lt_hold
            @dx = -1
          elsif rt_hold
            @dx = 1
          end
          if @dx != 0 || @dy != 0
            @cooldown = @repeat_delay
            return true
          end
        end
        false
      end
    end

    # 2D `cols x rows` focus grid (with an optional extra index such as a header Close `[X]` button at `cols * rows`).
    class FocusGrid
      getter cols : Int32
      getter rows : Int32
      property has_extra_top_right : Bool
      property wrap : Bool
      property index : Int32
      getter nav : Nav

      def initialize(
        @cols : Int32,
        @rows : Int32,
        @has_extra_top_right : Bool = false,
        initial : Int32 = 0,
        @wrap : Bool = true,
      )
        @index = initial
        @nav = Nav.new
      end

      def grid_count : Int32
        @cols * @rows
      end

      def extra_index : Int32
        @cols * @rows
      end

      def reset!(idx : Int32 = 0) : Nil
        @index = idx
        @nav.reset!
      end

      # Updates `@index` from DualShock 2 D-Pad / Left Stick and returns `true` when focus moved.
      def update(dt : Float32) : Bool
        return false unless @nav.poll(dt)
        old = @index
        gc = @cols * @rows
        if @has_extra_top_right && @index == gc
          if @nav.dy > 0 || @nav.dx < 0
            @index = @cols - 1
          elsif @nav.dy < 0 && @wrap
            @index = gc - 1
          end
        else
          row = @index // @cols
          col = @index % @cols
          if @nav.dy < 0
            if row == 0 && @has_extra_top_right
              @index = gc
            elsif row > 0
              @index = (row - 1) * @cols + col
            elsif @wrap
              @index = (@rows - 1) * @cols + col
            end
          elsif @nav.dy > 0
            if row + 1 < @rows
              @index = (row + 1) * @cols + col
            elsif @wrap
              @index = col
            end
          elsif @nav.dx < 0
            if col > 0
              @index = row * @cols + (col - 1)
            elsif @wrap
              @index = row * @cols + (@cols - 1)
            end
          elsif @nav.dx > 0
            if @has_extra_top_right && row == 0 && col == @cols - 1
              @index = gc
            elsif col + 1 < @cols
              @index = row * @cols + (col + 1)
            elsif @wrap
              @index = row * @cols
            end
          end
        end
        @index != old
      end
    end
  end
end
