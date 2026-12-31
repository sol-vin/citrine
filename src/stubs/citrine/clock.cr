# Citrine PlayStation 2 Real-Time Clock (Mechacon `sceCdRC` + OSD Timezone)
# Modular engine abstraction - require "citrine/clock"

module Citrine
  # Zero-allocation PlayStation 2 Real-Time Clock (RTC) & Gregorian Calendar engine.
  #
  # Reads the Sony PS2 CDVD Mechacon BCD hardware clock (`sceCdReadClock` in JST `UTC+9`)
  # together with the EE BIOS OSD timezone configuration (`GetOsdConfigParam`), converting
  # hardware BCD registers into UTC and local civil date/time with smooth 60 Hz sub-second
  # VSync phase interpolation and lunar phase calculation.
  module Clock
    @@initialized : Bool = false
    @@bios_offset_minutes : Int32 = 0
    @@utc_offset_minutes : Int32 = 0
    @@custom_offset : Bool = false

    @@raw_bcd_date : UInt32 = 0_u32
    @@raw_bcd_time : UInt32 = 0_u32
    @@last_hw_second : Int32 = -1
    @@subsecond : Float32 = 0.0_f32
    @@tick_edge : Bool = false

    @@utc_year : Int32 = 2026
    @@utc_month : Int32 = 1
    @@utc_day : Int32 = 1
    @@utc_hour : Int32 = 0
    @@utc_minute : Int32 = 0
    @@utc_second : Int32 = 0
    @@utc_epoch_days : Int32 = 20454

    @@year : Int32 = 2026
    @@month : Int32 = 1
    @@day : Int32 = 1
    @@hour : Int32 = 0
    @@minute : Int32 = 0
    @@second : Int32 = 0
    @@day_of_week : Int32 = 4 # 0=Sun..6=Sat
    @@day_of_year : Int32 = 1

    # Decodes a 2-digit Packed BCD byte (`0x00..0x99`) into integer `0..99`.
    def self.decode_bcd(byte_val : UInt32) : Int32
      hi = ((byte_val >> 4) & 0x0F_u32).to_i32
      lo = (byte_val & 0x0F_u32).to_i32
      hi * 10 + lo
    end

    # Returns true if `y` is a Gregorian leap year.
    def self.leap_year?(y : Int32) : Bool
      ((y % 4) == 0 && (y % 100) != 0) || ((y % 400) == 0)
    end

    # Returns the number of days in `m` (`1..12`) for year `y`.
    def self.days_in_month_for(y : Int32, m : Int32) : Int32
      case m
      when 1, 3, 5, 7, 8, 10, 12 then 31
      when 4, 6, 9, 11           then 30
      when 2                     then leap_year?(y) ? 29 : 28
      else                            30
      end
    end

    # Converts civil Gregorian `(y, m, d)` into days since `1970-01-01` (Howard Hinnant algorithm).
    def self.days_from_civil(y : Int32, m : Int32, d : Int32) : Int32
      yr = m <= 2 ? (y - 1) : y
      era = (yr >= 0 ? yr : (yr - 399)) // 400
      yoe = yr - era * 400
      mp = m > 2 ? (m - 3) : (m + 9)
      doy = (153 * mp + 2) // 5 + d - 1
      doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
      era * 146097 + doe - 719468
    end

    # Polls the PS2 Mechacon Real-Time Clock and advances smooth sub-second phase by `dt`.
    # Returns `true` on frames where the hardware second hand ticked forward.
    def self.update(dt : Float32 = Citrine.get_frame_time) : Bool
      if !@@initialized
        tz_biased = Citrine.rtc_seed(4).to_i32
        if tz_biased > 0
          off = tz_biased - 2048
          off = -720 if off < -720
          off = 840 if off > 840
          @@bios_offset_minutes = off
        else
          @@bios_offset_minutes = 0
        end
        if !@@custom_offset
          @@utc_offset_minutes = @@bios_offset_minutes
        end
        @@initialized = true
      end

      @@raw_bcd_date = Citrine.rtc_seed(2)
      @@raw_bcd_time = Citrine.rtc_seed(3)

      jst_sec = decode_bcd((@@raw_bcd_time >> 8) & 0xFF_u32)
      jst_min = decode_bcd((@@raw_bcd_time >> 16) & 0xFF_u32)
      jst_hr = decode_bcd((@@raw_bcd_time >> 24) & 0xFF_u32)

      jst_day = decode_bcd((@@raw_bcd_date >> 8) & 0xFF_u32)
      jst_mon = decode_bcd((@@raw_bcd_date >> 16) & 0xFF_u32)
      jst_yr = 2000 + decode_bcd((@@raw_bcd_date >> 24) & 0xFF_u32)

      # Fallback guard if hardware returned all-zero BCD before CDVD init
      if jst_mon < 1 || jst_mon > 12 || jst_day < 1 || jst_day > 31
        jst_yr = 2026
        jst_mon = 12
        jst_day = 31
      end
      jst_sec = 0 if jst_sec < 0 || jst_sec > 59
      jst_min = 0 if jst_min < 0 || jst_min > 59
      jst_hr = 0 if jst_hr < 0 || jst_hr > 23

      if @@last_hw_second < 0
        @@last_hw_second = jst_sec
        @@subsecond = 0.0_f32
        @@tick_edge = false
      elsif jst_sec != @@last_hw_second
        @@last_hw_second = jst_sec
        @@subsecond = 0.0_f32
        @@tick_edge = true
      else
        @@tick_edge = false
        step = dt > 0.0_f32 && dt < 0.25_f32 ? dt : (1.0_f32 / 60.0_f32)
        @@subsecond += step
        @@subsecond = 0.999_f32 if @@subsecond > 0.999_f32
      end

      # Sony PS2 Mechacon stores time in JST (UTC + 9 hours = +540 minutes)
      jst_days = days_from_civil(jst_yr, jst_mon, jst_day)
      jst_min_of_day = jst_hr * 60 + jst_min

      # Convert JST -> UTC (-540 minutes)
      utc_total_min = jst_min_of_day - 540
      utc_days = jst_days
      while utc_total_min < 0
        utc_total_min += 1440
        utc_days -= 1
      end
      while utc_total_min >= 1440
        utc_total_min -= 1440
        utc_days += 1
      end

      @@utc_epoch_days = utc_days
      @@utc_hour = utc_total_min // 60
      @@utc_minute = utc_total_min % 60
      @@utc_second = jst_sec
      apply_civil_from_days_utc(utc_days)

      # Convert UTC -> Active Local Timezone (+@@utc_offset_minutes)
      loc_total_min = utc_total_min + @@utc_offset_minutes
      loc_days = utc_days
      while loc_total_min < 0
        loc_total_min += 1440
        loc_days -= 1
      end
      while loc_total_min >= 1440
        loc_total_min -= 1440
        loc_days += 1
      end

      @@hour = loc_total_min // 60
      @@minute = loc_total_min % 60
      @@second = jst_sec
      apply_civil_from_days_local(loc_days)

      dow = (loc_days + 4) % 7
      dow += 7 if dow < 0
      @@day_of_week = dow
      @@day_of_year = loc_days - days_from_civil(@@year, 1, 1) + 1

      @@tick_edge
    end

    private def self.apply_civil_from_days_utc(z : Int32) : Nil
      zz = z + 719468
      era = (zz >= 0 ? zz : (zz - 146096)) // 146097
      doe = zz - era * 146097
      yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
      yr = yoe + era * 400
      doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
      mp = (5 * doy + 2) // 153
      d = doy - (153 * mp + 2) // 5 + 1
      m = mp < 10 ? (mp + 3) : (mp - 9)
      @@utc_year = m <= 2 ? (yr + 1) : yr
      @@utc_month = m
      @@utc_day = d
      nil
    end

    private def self.apply_civil_from_days_local(z : Int32) : Nil
      zz = z + 719468
      era = (zz >= 0 ? zz : (zz - 146096)) // 146097
      doe = zz - era * 146097
      yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
      yr = yoe + era * 400
      doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
      mp = (5 * doy + 2) // 153
      d = doy - (153 * mp + 2) // 5 + 1
      m = mp < 10 ? (mp + 3) : (mp - 9)
      @@year = m <= 2 ? (yr + 1) : yr
      @@month = m
      @@day = d
      nil
    end

    def self.year : Int32
      @@year
    end

    def self.month : Int32
      @@month
    end

    def self.day : Int32
      @@day
    end

    def self.hour : Int32
      @@hour
    end

    def self.hour_12 : Int32
      h = @@hour % 12
      h == 0 ? 12 : h
    end

    def self.pm? : Bool
      @@hour >= 12
    end

    def self.minute : Int32
      @@minute
    end

    def self.second : Int32
      @@second
    end

    def self.subsecond : Float32
      @@subsecond
    end

    def self.millisecond : Int32
      ms = (@@subsecond * 1000.0_f32).to_i32
      ms > 999 ? 999 : (ms < 0 ? 0 : ms)
    end

    def self.smooth_second : Float32
      @@second.to_f32 + @@subsecond
    end

    def self.smooth_minute : Float32
      @@minute.to_f32 + (smooth_second / 60.0_f32)
    end

    def self.smooth_hour : Float32
      @@hour.to_f32 + (smooth_minute / 60.0_f32)
    end

    def self.day_of_week : Int32
      @@day_of_week
    end

    def self.day_of_year : Int32
      @@day_of_year
    end

    def self.days_in_month : Int32
      days_in_month_for(@@year, @@month)
    end

    def self.days_in_year : Int32
      leap_year?(@@year) ? 366 : 365
    end

    def self.tick_edge? : Bool
      @@tick_edge
    end

    def self.raw_bcd_date : UInt32
      @@raw_bcd_date
    end

    def self.raw_bcd_time : UInt32
      @@raw_bcd_time
    end

    def self.utc_year : Int32
      @@utc_year
    end

    def self.utc_month : Int32
      @@utc_month
    end

    def self.utc_day : Int32
      @@utc_day
    end

    def self.utc_hour : Int32
      @@utc_hour
    end

    def self.utc_minute : Int32
      @@utc_minute
    end

    def self.utc_second : Int32
      @@utc_second
    end

    def self.bios_offset_minutes : Int32
      @@bios_offset_minutes
    end

    def self.utc_offset_minutes : Int32
      @@utc_offset_minutes
    end

    def self.utc_offset_minutes=(minutes : Int32) : Int32
      clamped = minutes < -720 ? -720 : (minutes > 840 ? 840 : minutes)
      @@utc_offset_minutes = clamped
      @@custom_offset = true
      clamped
    end

    def self.use_bios_timezone! : Int32
      @@custom_offset = false
      @@utc_offset_minutes = @@bios_offset_minutes
      @@utc_offset_minutes
    end

    # Computes synodic lunar phase in `[0.0, 1.0)` (`0.0`=New, `0.25`=First Quarter, `0.5`=Full, `0.75`=Last Quarter).
    def self.moon_phase : Float32
      sec_of_day = (@@utc_hour * 3600 + @@utc_minute * 60 + @@utc_second).to_f32 + @@subsecond
      days_since = (@@utc_epoch_days - 10962).to_f32 + (sec_of_day / 86400.0_f32) - 0.7597_f32
      cycles = days_since / 29.530588_f32
      whole = cycles.floor
      frac = cycles - whole
      frac < 0.0_f32 ? (frac + 1.0_f32) : frac
    end

    def self.weekday_short(dow : Int32 = @@day_of_week) : String
      case dow
      when 0 then "SUN"
      when 1 then "MON"
      when 2 then "TUE"
      when 3 then "WED"
      when 4 then "THU"
      when 5 then "FRI"
      else        "SAT"
      end
    end

    def self.weekday_name(dow : Int32 = @@day_of_week) : String
      case dow
      when 0 then "SUNDAY"
      when 1 then "MONDAY"
      when 2 then "TUESDAY"
      when 3 then "WEDNESDAY"
      when 4 then "THURSDAY"
      when 5 then "FRIDAY"
      else        "SATURDAY"
      end
    end

    def self.month_short(m : Int32 = @@month) : String
      case m
      when  1 then "JAN"
      when  2 then "FEB"
      when  3 then "MAR"
      when  4 then "APR"
      when  5 then "MAY"
      when  6 then "JUN"
      when  7 then "JUL"
      when  8 then "AUG"
      when  9 then "SEP"
      when 10 then "OCT"
      when 11 then "NOV"
      else         "DEC"
      end
    end

    def self.month_name(m : Int32 = @@month) : String
      case m
      when  1 then "JANUARY"
      when  2 then "FEBRUARY"
      when  3 then "MARCH"
      when  4 then "APRIL"
      when  5 then "MAY"
      when  6 then "JUNE"
      when  7 then "JULY"
      when  8 then "AUGUST"
      when  9 then "SEPTEMBER"
      when 10 then "OCTOBER"
      when 11 then "NOVEMBER"
      else         "DECEMBER"
      end
    end
  end
end
