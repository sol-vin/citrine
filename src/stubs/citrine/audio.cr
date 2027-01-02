# Citrine PS2 Audio Subsystem & SPU2 Memory Budgeting Architecture
# Modular engine abstraction - require "citrine/audio"

require "../citrine"

module Citrine
  # SPU2 Hardware Audio Subsystem with 2MB sound memory auditing,
  # multi-channel audio mixing buses (Master, Music, SFX, Voice),
  # declarative sound banks, tiered sample lifecycles (:pinned, :cached, :transient),
  # LRU sound memory eviction, and dedicated optical disc streaming.
  module Audio
    # SPU2 Sound Memory Capacity: 2 MB (2,097,152 bytes)
    SPU2_RAM_TOTAL = 2 * 1024 * 1024 # 2,097,152 bytes

    # Audio Mixing Buses
    enum Bus
      Master
      Music
      SFX
      Voice
    end

    # Stream repeat modes
    enum RepeatMode
      All
      One
      Off
    end

    # Lifecycle policy for audio samples in SPU2 sound RAM.
    enum Policy
      # Permanently resident in SPU2 RAM (UI sounds, player weapons, core SFX). Never evicted.
      Pinned
      # Loaded on demand; subject to Least-Recently-Used (LRU) eviction when SPU2 RAM is constrained.
      Cached
      # Transient one-shot (e.g. cutscene voice line); scheduled for unloading immediately after playback.
      Transient
    end

    # Playback voice channel priority for SPU2 hardware voice allocation.
    enum Priority
      Ambient  = 0
      Normal   = 1
      High     = 2
      Critical = 3
    end

    # -----------------------------------------------------------------------
    # First-Class Sound Effect Primitive
    # -----------------------------------------------------------------------

    struct Sound
      property handle : UInt32
      property path : String
      property bus : Bus

      def initialize(@handle : UInt32, @path : String = "", @bus : Bus = Bus::SFX)
      end

      # Loads a `.vag` SPU2 4-bit ADPCM sound effect into SPU2 RAM (`0x24000..0x1FFFFF`).
      def self.load(path : String, bus : Bus = Bus::SFX) : Sound
        eff = path
        h = Citrine.load_sound(eff)
        if h == 0_u32 && (eff.ends_with?(".wav") || eff.ends_with?(".ogg") || eff.ends_with?(".mp3"))
          eff = eff[0, eff.bytesize - 4] + ".vag"
          h = Citrine.load_sound(eff)
        end
        Sound.new(h, eff, bus)
      end

      def valid? : Bool
        @handle > 0_u32
      end

      # Exact playback duration in seconds computed directly from the loaded SPU2 VAGp descriptor.
      def duration : Float32
        @handle > 0_u32 ? Citrine.sound_duration(@handle) : 0.0_f32
      end

      # Plays this sound effect with bus-attenuated volume, pitch, and stereo panning (-1.0 to 1.0)
      def play(volume : Number = 1.0, pitch : Number = 1.0, pan : Number = 0.0) : Nil
        return if @handle == 0_u32
        eff_vol = Audio.compute_effective_volume(@bus, volume)
        return if eff_vol <= 0
        Citrine.set_sound_volume(@handle, eff_vol)
        if pitch.to_f32 != 1.0_f32
          Citrine.set_sound_pitch(@handle, pitch.to_f32)
        end
        Citrine.play_sound(@handle)
      end

      # Plays with subtle randomized pitch variation (+/- pitch_variance)
      def play_varied(pitch_variance : Number = 0.1, volume : Number = 1.0) : Nil
        r = ((Audio.sound_clock * 1000.0_f32).to_i % 100).to_f32 / 100.0_f32
        pitch = 1.0_f32 + (r - 0.5_f32) * 2.0_f32 * pitch_variance.to_f32
        play(volume: volume, pitch: pitch)
      end

      # 2D Positional audio: calculates stereo panning (-1.0 to 1.0) and distance attenuation
      def play_at(
        source_x : Number, source_y : Number,
        listener_x : Number, listener_y : Number,
        max_dist : Number = 300.0,
      ) : Nil
        dx = source_x.to_f32 - listener_x.to_f32
        dy = source_y.to_f32 - listener_y.to_f32
        dist = Math.sqrt(dx * dx + dy * dy).to_f32
        return if dist >= max_dist.to_f32

        pan = (dx / max_dist.to_f32).clamp(-1.0_f32, 1.0_f32)
        atten = (1.0_f32 - (dist / max_dist.to_f32)).clamp(0.0_f32, 1.0_f32)
        play(volume: atten, pan: pan)
      end

      def stop : Nil
        Citrine.stop_sound(@handle)
      end

      def unload : Nil
        if @handle > 0_u32
          Citrine.unload_sound(@handle)
          @handle = 0_u32
        end
      end

      def playing? : Bool
        @handle > 0_u32
      end
    end

    # Managed collection of related `.vag` clips (footsteps, voice lines, randomized impacts)
    # supporting round-robin `#play_next`, non-repeating `#play_random`, `#play(idx)`, and `#stop_all`.
    class SoundGroup
      getter clips : Array(Sound)
      property bus : Bus
      property cursor : Int32
      @last_rand : Int32
      @bag : Array(Int32)
      @bag_pos : Int32

      def initialize(@bus : Bus = Bus::SFX)
        @clips = [] of Sound
        @cursor = 0
        @last_rand = -1
        @bag = [] of Int32
        @bag_pos = 0
      end

      def self.load(paths : Array(String), bus : Bus = Bus::SFX) : SoundGroup
        grp = SoundGroup.new(bus)
        i = 0
        while i < paths.size
          grp.add(paths[i])
          i += 1
        end
        grp
      end

      def add(path : String) : Sound
        s = Sound.load(path, @bus)
        @clips << s
        s
      end

      def size : Int32
        @clips.size
      end

      def empty? : Bool
        @clips.empty?
      end

      def [](idx : Int32) : Sound
        @clips[idx]
      end

      def duration(idx : Int32) : Float32
        return 0.0_f32 if idx < 0 || idx >= @clips.size
        @clips[idx].duration
      end

      # Plays clip `idx` and returns its duration in seconds.
      def play(idx : Int32, volume : Number = 1.0, pitch : Number = 1.0) : Float32
        return 0.0_f32 if idx < 0 || idx >= @clips.size
        s = @clips[idx]
        s.play(volume: volume, pitch: pitch)
        s.duration
      end

      # Plays the next clip in round-robin order and returns its duration in seconds.
      def play_next(volume : Number = 1.0, pitch : Number = 1.0) : Float32
        n = @clips.size
        return 0.0_f32 if n == 0
        idx = @cursor % n
        @cursor = idx + 1
        play(idx, volume, pitch)
      end

      # Selects the next clip index using a hardware-seeded Fisher-Yates shuffle bag
      # so every clip plays once per cycle in random order without starvation or
      # immediate back-to-back repeats across reshuffles.
      def next_random_index : Int32
        n = @clips.size
        return -1 if n <= 0
        return 0 if n == 1

        if @bag.size != n || @bag_pos >= n
          refill_shuffle_bag!(n)
        end

        idx = @bag[@bag_pos]
        @bag_pos += 1
        @last_rand = idx
        idx
      end

      # Plays a clip using `#next_random_index` and returns its duration in seconds.
      def play_random(volume : Number = 1.0, pitch : Number = 1.0) : Float32
        idx = next_random_index
        return 0.0_f32 if idx < 0
        play(idx, volume, pitch)
      end

      private def refill_shuffle_bag!(n : Int32) : Nil
        if @bag.size != n
          @bag.clear
          i = 0
          while i < n
            @bag << i
            i += 1
          end
        end

        i = n - 1
        while i > 0
          j = (Citrine.rand & 0x7FFFFFFF) % (i + 1)
          tmp = @bag[i]
          @bag[i] = @bag[j]
          @bag[j] = tmp
          i -= 1
        end

        if @bag[0] == @last_rand
          swap_i = 1 + ((Citrine.rand & 0x7FFFFFFF) % (n - 1))
          tmp = @bag[0]
          @bag[0] = @bag[swap_i]
          @bag[swap_i] = tmp
        end

        @bag_pos = 0
        nil
      end

      def stop_all : Nil
        i = 0
        while i < @clips.size
          @clips[i].stop
          i += 1
        end
        nil
      end

      def unload : Nil
        i = 0
        while i < @clips.size
          @clips[i].unload
          i += 1
        end
        @clips.clear
        nil
      end
    end

    # -----------------------------------------------------------------------
    # Metadata and Memory State for an SPU2 Audio Sample
    # -----------------------------------------------------------------------

    class SoundClip
      property name : Symbol
      property path : String
      property size_bytes : Int32
      property policy : Policy
      property priority : Priority
      property handle : UInt32
      property is_loaded : Bool
      property last_played : Float32

      def initialize(
        @name : Symbol,
        @path : String,
        @size_bytes : Int32 = 32_768,
        @policy : Policy = Policy::Cached,
        @priority : Priority = Priority::Normal,
      )
        @handle = 0_u32
        @is_loaded = false
        @last_played = 0.0_f32
      end

      def load! : UInt32
        return @handle if @is_loaded
        Audio.ensure_memory(@size_bytes)
        @handle = Citrine.load_sound(@path)
        @is_loaded = true
        Audio.track_allocation(@size_bytes)
        @handle
      end

      def unload!
        return unless @is_loaded
        Citrine.stop_sound(@handle)
        @is_loaded = false
        Audio.track_deallocation(@size_bytes)
        @handle = 0_u32
      end
    end

    # Declarative Sound Bank grouping related sound effects with a strict memory budget.
    class Bank
      property name : Symbol
      property budget_bytes : Int32
      property clips : Hash(Symbol, SoundClip)
      property streams : Hash(Symbol, String)

      def initialize(@name : Symbol, @budget_bytes : Int32 = 512 * 1024)
        @clips = Hash(Symbol, SoundClip).new
        @streams = Hash(Symbol, String).new
      end

      def sound(
        name : Symbol,
        path : String,
        size_bytes : Int32 = 32_768,
        pinned : Bool = false,
        cached : Bool = false,
        transient : Bool = false,
        priority : Priority = Priority::Normal,
      )
        pol = if pinned
                Policy::Pinned
              elsif transient
                Policy::Transient
              else
                Policy::Cached
              end

        clip = SoundClip.new(name, path, size_bytes, pol, priority)
        @clips[name] = clip
        Audio.register_clip(clip)
      end

      def stream(name : Symbol, path : String)
        @streams[name] = path
      end

      def load_all(include_cached : Bool = false)
        @clips.each_value do |clip|
          if clip.policy == Policy::Pinned || include_cached
            clip.load!
          end
        end
      end

      def unload_all
        @clips.each_value(&.unload!)
      end

      def total_size_bytes : Int32
        @clips.values.sum(&.size_bytes)
      end
    end

    # -----------------------------------------------------------------------
    # Audio State & Bus Mixer Storage
    # -----------------------------------------------------------------------

    @@active_banks = Hash(Symbol, Bank).new
    @@all_clips = Hash(Symbol, SoundClip).new
    @@used_spu2_bytes : Int32 = 0
    @@sound_clock : Float32 = 0.0_f32

    # Audio Bus Volumes (0.0 .. 1.0)
    @@master_volume : Float32 = 1.0_f32
    @@music_volume : Float32 = 1.0_f32
    @@sfx_volume : Float32 = 1.0_f32
    @@voice_volume : Float32 = 1.0_f32
    @@muted_buses_mask : UInt32 = 0_u32

    # Music & SFX Pause State
    @@music_playing : Bool = false
    @@music_paused : Bool = false
    @@music_loop : Bool = true
    @@music_time : Float32 = 0.0_f32
    @@music_duration : Float32 = 0.0_f32
    @@current_music_track : Int32 = 0
    @@last_sent_hw_vol : Int32 = -1
    @@sfx_paused : Bool = false
    @@paused_master_vol : Float32 = 1.0_f32

    # -----------------------------------------------------------------------
    # Audio Bus Mixer Controls
    # -----------------------------------------------------------------------

    def self.sound_clock : Float32
      @@sound_clock
    end

    def self.master_volume : Float32
      @@master_volume
    end

    def self.master_volume=(vol : Number)
      norm = (vol > 1.0 ? vol / 255.0 : vol).to_f32.clamp(0.0_f32, 1.0_f32)
      @@master_volume = norm
      update_hardware_stream_volume
    end

    def self.music_volume : Float32
      @@music_volume
    end

    def self.music_volume=(vol : Number)
      norm = (vol > 1.0 ? vol / 255.0 : vol).to_f32.clamp(0.0_f32, 1.0_f32)
      @@music_volume = norm
      update_hardware_stream_volume
    end

    def self.sfx_volume : Float32
      @@sfx_volume
    end

    def self.sfx_volume=(vol : Number)
      norm = (vol > 1.0 ? vol / 255.0 : vol).to_f32.clamp(0.0_f32, 1.0_f32)
      @@sfx_volume = norm
    end

    def self.voice_volume : Float32
      @@voice_volume
    end

    def self.voice_volume=(vol : Number)
      norm = (vol > 1.0 ? vol / 255.0 : vol).to_f32.clamp(0.0_f32, 1.0_f32)
      @@voice_volume = norm
    end

    private def self.resolve_bus(bus : Symbol | Bus) : Bus
      if bus.is_a?(Symbol)
        case bus
        when :master then Bus::Master
        when :music  then Bus::Music
        when :sfx    then Bus::SFX
        when :voice  then Bus::Voice
        else              Bus::Master
        end
      else
        bus
      end
    end

    def self.reset_buses
      @@master_volume = 1.0_f32
      @@music_volume = 1.0_f32
      @@sfx_volume = 1.0_f32
      @@voice_volume = 1.0_f32
      @@muted_buses_mask = 0_u32
      @@last_sent_hw_vol = -1
    end

    def self.set_bus_volume(bus : Symbol | Bus, vol : Number)
      norm = (vol > 1.0 ? vol / 255.0 : vol).to_f32.clamp(0.0_f32, 1.0_f32)
      case resolve_bus(bus)
      when Bus::Master then self.master_volume = norm
      when Bus::Music  then self.music_volume = norm
      when Bus::SFX    then self.sfx_volume = norm
      when Bus::Voice  then self.voice_volume = norm
      end
    end

    def self.bus_volume(bus : Symbol | Bus) : Float32
      case resolve_bus(bus)
      when Bus::Master then @@master_volume
      when Bus::Music  then @@music_volume
      when Bus::SFX    then @@sfx_volume
      when Bus::Voice  then @@voice_volume
      else                  @@master_volume
      end
    end

    def self.mute_bus(bus : Symbol | Bus)
      mute(bus)
    end

    def self.unmute_bus(bus : Symbol | Bus)
      unmute(bus)
    end

    def self.bus_muted?(bus : Symbol | Bus) : Bool
      muted?(bus)
    end

    def self.effective_volume(bus : Symbol | Bus, volume : Number = 1.0) : Float32
      b = resolve_bus(bus)
      return 0.0_f32 if muted?(b) || muted?(Bus::Master)
      bus_gain = case b
                 when Bus::Master then 1.0_f32
                 when Bus::Music  then @@music_volume
                 when Bus::SFX    then @@sfx_volume
                 when Bus::Voice  then @@voice_volume
                 else                  1.0_f32
                 end
      clip_gain = (volume > 1.0 ? volume / 255.0 : volume).to_f32.clamp(0.0_f32, 1.0_f32)
      @@master_volume * bus_gain * clip_gain
    end

    def self.effective_hw_volume(bus : Symbol | Bus, volume : Number = 1.0) : Int32
      compute_effective_volume(resolve_bus(bus), volume)
    end

    def self.calculate_positional(source_x : Float32, source_y : Float32, listener_x : Float32, listener_y : Float32, max_dist : Float32 = 400.0_f32) : Tuple(Float32, Float32, Float32)
      dx = source_x - listener_x
      dy = source_y - listener_y
      dist = Math.sqrt(dx * dx + dy * dy).to_f32

      att = (1.0_f32 - (dist / max_dist)).clamp(0.0_f32, 1.0_f32)
      pan = (dx / max_dist).clamp(-1.0_f32, 1.0_f32)
      pitch = 1.0_f32
      {att, pitch, pan}
    end

    def self.mute(bus : Symbol | Bus)
      b = resolve_bus(bus)
      @@muted_buses_mask |= (1_u32 << b.value)
      update_hardware_stream_volume if b == Bus::Music || b == Bus::Master
    end

    def self.unmute(bus : Symbol | Bus)
      b = resolve_bus(bus)
      @@muted_buses_mask &= ~(1_u32 << b.value)
      update_hardware_stream_volume if b == Bus::Music || b == Bus::Master
    end

    def self.muted?(bus : Symbol | Bus) : Bool
      b = resolve_bus(bus)
      ((@@muted_buses_mask & (1_u32 << b.value)) != 0_u32) || ((@@muted_buses_mask & (1_u32 << Bus::Master.value)) != 0_u32)
    end

    # Computes hardware volume (0..255) after bus attenuation and mute mask
    def self.compute_effective_volume(bus : Bus, volume : Number = 1.0) : Int32
      return 0 if muted?(bus) || muted?(Bus::Master)
      bus_gain = case bus
                 when Bus::Master then 1.0_f32
                 when Bus::Music  then @@music_volume
                 when Bus::SFX    then @@sfx_volume
                 when Bus::Voice  then @@voice_volume
                 else                  1.0_f32
                 end
      clip_gain = (volume > 1.0 ? volume / 255.0 : volume).to_f32.clamp(0.0_f32, 1.0_f32)
      eff = (@@master_volume * bus_gain * clip_gain * 255.0_f32).round.to_i
      eff.clamp(0, 255)
    end

    private def self.update_hardware_stream_volume(force : Bool = false)
      eff = compute_effective_volume(Bus::Music, 1.0)
      if force || eff != @@last_sent_hw_vol
        @@last_sent_hw_vol = eff
        Citrine.set_stream_volume(eff)
      end
    end

    # -----------------------------------------------------------------------
    # Direct Sound Effects & SPU2 Allocation
    # -----------------------------------------------------------------------

    # Loads SPU2 sound effect sample from disc into sound memory and returns Sound object
    def self.load_sound(path : String, bus : Bus = Bus::SFX) : Sound
      Sound.load(path, bus)
    end

    def self.load_sfx(path : String) : Sound
      Sound.load(path, Bus::SFX)
    end

    def self.load_voice(path : String) : Sound
      Sound.load(path, Bus::Voice)
    end

    # Fires a one-shot sound effect by path or handle
    def self.play_sound(path_or_handle : String | UInt32, volume : Number = 1.0, pitch : Number = 1.0, pan : Number = 0.0) : Nil
      handle = path_or_handle.is_a?(String) ? Citrine.load_sound(path_or_handle) : path_or_handle
      snd = Sound.new(handle, path_or_handle.is_a?(String) ? path_or_handle : "")
      snd.play(volume: volume, pitch: pitch, pan: pan)
    end

    # Fires a one-shot sound effect with randomized pitch variance
    def self.play_sound_varied(path_or_handle : String | UInt32, pitch_variance : Number = 0.1, volume : Number = 1.0) : Nil
      handle = path_or_handle.is_a?(String) ? Citrine.load_sound(path_or_handle) : path_or_handle
      snd = Sound.new(handle, path_or_handle.is_a?(String) ? path_or_handle : "")
      snd.play_varied(pitch_variance: pitch_variance, volume: volume)
    end

    # Fires a 2D positional sound effect with stereo panning and distance falloff
    def self.play_sound_at(
      path_or_handle : String | UInt32,
      source_x : Number, source_y : Number,
      listener_x : Number, listener_y : Number,
      max_dist : Number = 300.0,
    ) : Nil
      handle = path_or_handle.is_a?(String) ? Citrine.load_sound(path_or_handle) : path_or_handle
      snd = Sound.new(handle, path_or_handle.is_a?(String) ? path_or_handle : "")
      snd.play_at(source_x, source_y, listener_x, listener_y, max_dist)
    end

    # -----------------------------------------------------------------------
    # SPU2 Memory Tracking & Eviction
    # -----------------------------------------------------------------------

    def self.used_memory : Int32
      @@used_spu2_bytes
    end

    def self.free_memory : Int32
      SPU2_RAM_TOTAL - @@used_spu2_bytes
    end

    def self.track_allocation(bytes : Int32)
      @@used_spu2_bytes += bytes
    end

    def self.track_deallocation(bytes : Int32)
      @@used_spu2_bytes -= bytes
      @@used_spu2_bytes = 0 if @@used_spu2_bytes < 0
    end

    def self.register_clip(clip : SoundClip)
      @@all_clips[clip.name] = clip
    end

    def self.ensure_memory(required_bytes : Int32)
      return if free_memory >= required_bytes
      candidates = @@all_clips.values.select { |c| c.is_loaded && c.policy == Policy::Cached }
      candidates.sort_by!(&.last_played)
      candidates.each do |clip|
        break if free_memory >= required_bytes
        clip.unload!
      end
      if free_memory < required_bytes
        Citrine.puts("[CITRINE AUDIO WARNING] SPU2 RAM budget constrained: #{free_memory} bytes free, requested #{required_bytes} bytes")
      end
    end

    def self.bank(name : Symbol, budget : Int32 = 512 * 1024, &block : Bank -> Nil) : Bank
      b = Bank.new(name, budget)
      yield b
      @@active_banks[name] = b
      b.load_all(include_cached: false)
      b
    end

    def self.get_bank(name : Symbol) : Bank?
      @@active_banks[name]?
    end

    def self.with_bank(name : Symbol, &block : Bank -> Nil)
      if b = @@active_banks[name]?
        b.load_all(include_cached: false)
        begin
          yield b
        ensure
          b.unload_all
        end
      end
    end

    def self.play(
      name : Symbol,
      volume : Number = 1.0,
      pitch : Number = 1.0,
      pan : Number = 0.0,
      priority : Priority? = nil,
    )
      @@sound_clock += 0.016667_f32
      if clip = @@all_clips[name]?
        handle = clip.load!
        clip.last_played = @@sound_clock
        eff = compute_effective_volume(Bus::SFX, volume)
        Citrine.set_sound_volume(handle, eff)
        Citrine.set_sound_pitch(handle, pitch.to_f32)
        Citrine.play_sound(handle)
        clip.unload! if clip.policy == Policy::Transient
      end
    end

    def self.stop(name : Symbol)
      if clip = @@all_clips[name]?
        Citrine.stop_sound(clip.handle) if clip.is_loaded
      end
    end

    # -----------------------------------------------------------------------
    # Unified Streaming Music Engine (0 SPU2 RAM - Optical IOP DMA Ring Buffer)
    # -----------------------------------------------------------------------

    def self.play_music(track_or_path : String | Int32, loop : Bool = true, volume : Number = 1.0) : Bool
      update_hardware_stream_volume
      @@music_loop = loop
      if track_or_path.is_a?(String)
        @@music_duration = probe_cas_duration(track_or_path)
        @@music_time = 0.0_f32
        @@music_playing = true
        @@music_paused = false
        Citrine.play_stream(track_or_path)
      else
        # Int32 track index (including track 0, where unboxed 0 == 0x00000000!)
        @@current_music_track = track_or_path
        @@music_time = 0.0_f32
        @@music_playing = true
        @@music_paused = false
        Citrine.play_stream(track_or_path)
      end
    end

    # Advances the active optical `.cas` stream clock by `dt` seconds while unpaused.
    # Automatically wraps around `music_duration` for looping tracks or stops at `music_duration` for one-shot sequences.
    def self.update_stream_clock(dt : Float32) : Float32
      if @@music_playing && !@@music_paused
        @@music_time += dt
        if @@music_duration > 0.01_f32 && @@music_time >= @@music_duration
          if @@music_loop
            while @@music_time >= @@music_duration
              @@music_time -= @@music_duration
            end
          else
            @@music_time = @@music_duration
            @@music_playing = false
          end
        end
      end
      @@music_time
    end

    def self.stream_elapsed_seconds : Float32
      @@music_time
    end

    private def self.probe_cas_duration(path : String) : Float32
      hdr = Bytes.new(32)
      got = File.read_at(path, 0, hdr, 32)
      dur_sec = 0.0_f32
      if got >= 28 && hdr[0] == 0x43_u8 && hdr[1] == 0x41_u8 && hdr[2] == 0x53_u8
        dur_ms = hdr[24].to_u32 | (hdr[25].to_u32 << 8) | (hdr[26].to_u32 << 16) | (hdr[27].to_u32 << 24)
        dur_sec = dur_ms.to_f32 * 0.001_f32
        flags = hdr[6].to_u32 | (hdr[7].to_u32 << 8)
        @@music_loop = (flags & 1_u32) != 0_u32
      end
      dur_sec
    end

    def self.pause_music : Bool
      @@music_paused = true if @@music_playing
      Citrine.pause_stream
    end

    def self.resume_music : Bool
      @@music_paused = false
      Citrine.resume_stream
    end

    def self.stop_music : Bool
      @@music_playing = false
      @@music_paused = false
      @@music_time = 0.0_f32
      Citrine.stop_stream
    end

    # Freezes all active SPU2 `.vag` sound effects (`Voices 2..21`) at their exact ADPCM sample position.
    def self.pause_sounds : Bool
      @@sfx_paused = true
      @@paused_master_vol = @@master_volume
      Citrine.pause_sounds
    end

    # Resumes all paused SPU2 `.vag` sound effects (`Voices 2..21`), rescaling volumes if `Audio.master_volume` changed while paused.
    def self.resume_sounds : Bool
      if @@sfx_paused
        @@sfx_paused = false
        if (@@master_volume - @@paused_master_vol).abs > 0.001_f32
          scale = @@paused_master_vol > 0.001_f32 ? ((@@master_volume / @@paused_master_vol) * 256.0_f32).round.to_i.clamp(0, 1024) : 0
          return Citrine.resume_sounds(scale)
        end
      end
      Citrine.resume_sounds
    end

    # Immediately stops and keys off all active or paused SPU2 `.vag` sound effects (`Voices 2..21`).
    def self.stop_all_sounds : Bool
      @@sfx_paused = false
      Citrine.stop_all_sounds
    end

    # Pauses both the optical `.cas` music stream and all active SPU2 `.vag` sound effects.
    def self.pause_all : Bool
      pause_music
      pause_sounds
      true
    end

    # Resumes both the optical `.cas` music stream and all paused SPU2 `.vag` sound effects.
    def self.resume_all : Bool
      resume_music
      resume_sounds
      true
    end

    # Stops both the optical `.cas` music stream and all SPU2 `.vag` sound effects.
    def self.stop_all : Bool
      stop_music
      stop_all_sounds
      true
    end

    def self.seek_music(seconds : Number) : Bool
      @@music_time = seconds.to_f32
      Citrine.seek_stream(seconds.to_f32)
    end

    def self.music_playing? : Bool
      @@music_playing && !@@music_paused
    end

    def self.music_paused? : Bool
      @@music_paused
    end

    def self.music_stopped? : Bool
      !@@music_playing
    end

    def self.music_time : Float32
      @@music_time
    end

    def self.music_duration : Float32
      @@music_duration
    end

    def self.current_music_track : Int32
      @@current_music_track
    end

    # Legacy Stream forwarding
    def self.play_stream(track_or_name : Symbol | String | Int32) : Bool
      if track_or_name.is_a?(Symbol)
        @@active_banks.each_value do |b|
          if path = b.streams[track_or_name]?
            return play_music(path)
          end
        end
      else
        return play_music(track_or_name)
      end
      false
    end

    def self.stop_stream : Bool
      stop_music
    end

    def self.pause_stream : Bool
      pause_music
    end

    def self.resume_stream : Bool
      resume_music
    end

    def self.set_volume(vol : Int32) : Int32
      clamped = vol.clamp(0, 255)
      @@master_volume = clamped.to_f32 / 255.0_f32
      update_hardware_stream_volume(true)
      clamped
    end

    def self.play_cdda(track : Int32) : Bool
      Citrine.play_cdda_track(track)
    end

    def self.play_cdda_track(track : Int32) : Bool
      Citrine.play_cdda_track(track)
    end

    def self.stop_cdda : Bool
      Citrine.stop_cdda
    end

    # Hardware-accelerated Sony SPU2 16-byte ADPCM block encoder (28 `Int16` samples -> 16B Filter-1 ADPCM block).
    # Lowered on PS2 directly to R5900 `Citrine_EncodeAdpcmBlocks`.
    def self.encode_adpcm_blocks(
      pcm_ptr : Pointer(Int16),
      num_blocks : Int32,
      stride : Int32,
      loop_flag : Int32,
      out_ptr : Pointer(UInt8),
      hist_ptr : Pointer(Int32),
    ) : Int32
      return 0 if num_blocks <= 0
      eff_stride = stride > 0 ? stride : 1
      h1 = hist_ptr.null? ? 0 : hist_ptr[0]
      b = 0
      while b < num_blocks
        base_idx = b * 28 * eff_stride
        max_err = 0
        sim_prev = h1
        i = 0
        while i < 28
          s = pcm_ptr[base_idx + i * eff_stride].to_i32
          pred = ((sim_prev * 60) + 32) >> 6
          diff = s - pred
          diff = -diff if diff < 0
          max_err = diff if diff > max_err
          sim_prev = s
          i += 1
        end
        shift = 12
        while shift > 0 && (max_err >> (12 - shift)) > 6
          shift -= 1
        end
        out_base = b * 16
        out_ptr[out_base] = (0x10 | shift).to_u8
        out_ptr[out_base + 1] = (loop_flag & 0xFF).to_u8
        step_shift = 12 - shift
        pair = 0
        while pair < 14
          s0 = pcm_ptr[base_idx + (pair * 2) * eff_stride].to_i32
          p0 = ((h1 * 60) + 32) >> 6
          d0 = s0 - p0
          n0 = step_shift > 0 ? ((d0 + (1 << (step_shift - 1))) >> step_shift) : d0
          n0 = -8 if n0 < -8
          n0 = 7 if n0 > 7
          h1 = (p0 + ((n0 << 12) >> shift)).clamp(-32768, 32767)

          s1 = pcm_ptr[base_idx + (pair * 2 + 1) * eff_stride].to_i32
          p1 = ((h1 * 60) + 32) >> 6
          d1 = s1 - p1
          n1 = step_shift > 0 ? ((d1 + (1 << (step_shift - 1))) >> step_shift) : d1
          n1 = -8 if n1 < -8
          n1 = 7 if n1 > 7
          h1 = (p1 + ((n1 << 12) >> shift)).clamp(-32768, 32767)

          out_ptr[out_base + 2 + pair] = ((n0 & 0x0F) | ((n1 & 0x0F) << 4)).to_u8
          pair += 1
        end
        b += 1
      end
      hist_ptr[0] = h1 unless hist_ptr.null?
      num_blocks
    end

    # Real-time low-latency PCM audio synthesizer & DSP stream driving PlayStation 2 SPU2 Voices 22 & 23
    # via `Citrine_EncodeAdpcmBlocks` and `Citrine.spu_stereo_ring` with zero steady-state heap allocations.
    class PcmStream
      MAX_BATCH_BLOCKS = 128

      getter sample_rate : Int32
      getter pitch_reg : Int32
      getter volume_reg : Int32
      getter played_blocks : Int32
      getter queued_blocks : Int32

      @stereo : Bool
      @is_open : Bool
      @is_paused : Bool
      @carry_frames : Int32
      @left_adpcm : Pointer(UInt8)
      @right_adpcm : Pointer(UInt8)
      @hist_buf : Pointer(Int32)
      @state_buf : Pointer(UInt8)
      @carry_pcm : Pointer(Int16)
      @stage_pcm : Pointer(Int16)

      def self.open(sample_rate : Int32 = 22_050, stereo : Bool = true, volume : Int32 = 0x3FFF) : PcmStream
        PcmStream.new(sample_rate, stereo, volume)
      end

      def initialize(raw_rate : Int32 = 22_050, @stereo : Bool = true, raw_vol : Int32 = 0x3FFF)
        @sample_rate = raw_rate.clamp(4_000, 48_000)
        @pitch_reg = (((@sample_rate * 4096) + 24_000) // 48_000).clamp(64, 0x3FFF)
        @volume_reg = raw_vol.clamp(0, 0x3FFF)
        @played_blocks = 0
        @queued_blocks = 0
        @carry_frames = 0
        @is_open = true
        @is_paused = false

        @left_adpcm = Pointer(UInt8).malloc(MAX_BATCH_BLOCKS * 16)
        @right_adpcm = Pointer(UInt8).malloc(@stereo ? (MAX_BATCH_BLOCKS * 16) : 16)
        @hist_buf = Pointer(Int32).malloc(4)
        @hist_buf[0] = 0
        @hist_buf[1] = 0
        @hist_buf[2] = 0
        @hist_buf[3] = 0
        @state_buf = Pointer(UInt8).malloc(16)
        i = 0
        while i < 16
          @state_buf[i] = 0_u8
          i += 1
        end
        @carry_pcm = Pointer(Int16).malloc(224)
        @stage_pcm = Pointer(Int16).malloc((MAX_BATCH_BLOCKS + 4) * 28 * 2)

        start_arg0 = (@pitch_reg & 0x3FFF) | (@stereo ? 0x10000 : 0)
        Citrine.spu_stereo_ring(1, start_arg0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
      end

      def stereo? : Bool
        @stereo
      end

      def open? : Bool
        @is_open
      end

      def valid? : Bool
        @is_open
      end

      def paused? : Bool
        @is_paused
      end

      def channels : Int32
        @stereo ? 2 : 1
      end

      private def read_state_i32(byte_off : Int32) : Int32
        @state_buf[byte_off].to_i32 |
          (@state_buf[byte_off + 1].to_i32 << 8) |
          (@state_buf[byte_off + 2].to_i32 << 16) |
          (@state_buf[byte_off + 3].to_i32 << 24)
      end

      # Polls the IOP `SD_VA_NAX` hardware ring state (`played_blocks` and `queued_blocks`).
      def poll_state : Int32
        return @played_blocks unless @is_open
        Citrine.spu_stereo_ring(5, 0, @stereo ? 1 : 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        @played_blocks = read_state_i32(4)
        @queued_blocks = read_state_i32(8)
        @played_blocks
      end

      def played_frames : Int32
        @played_blocks * 28
      end

      def queued_frames : Int32
        (@queued_blocks * 28) + @carry_frames
      end

      # Returns how many 28-frame ADPCM blocks (quantized to 4-block / 64-byte SPU2 AutoDMA bursts)
      # are needed to keep the SPU2 ring filled to `target_blocks`.
      def needed_blocks(target_blocks : Int32 = 36) : Int32
        return 0 unless @is_open && !@is_paused
        poll_state
        raw_need = target_blocks - @queued_blocks
        return 0 if raw_need <= 0
        aligned = (raw_need // 4) * 4
        if aligned == 0 && @queued_blocks < 4
          4
        else
          aligned
        end
      end

      # Returns how many PCM sample frames (`needed_blocks * 28`) should be synthesized this frame.
      def needed_frames(target_blocks : Int32 = 36) : Int32
        nb = needed_blocks(target_blocks)
        nb > 0 ? (nb * 28) : 0
      end

      # Resets and re-anchors the hardware SPU2 stereo ring at block 0 (`0` ring latency) while preserving `played_blocks`.
      def resync : Nil
        return unless @is_open
        @queued_blocks = 0
        @carry_frames = 0
        @hist_buf[0] = 0
        @hist_buf[1] = 0
        @hist_buf[2] = 0
        @hist_buf[3] = 0
        start_arg0 = (@pitch_reg & 0x3FFF) | (@stereo ? 0x10000 : 0)
        Citrine.spu_stereo_ring(1, start_arg0, @played_blocks, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        if @is_paused
          Citrine.spu_stereo_ring(2, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        end
        nil
      end

      # Encodes and streams `frames` PCM frames (`Int16` interleaved `[L0, R0, L1, R1, ...]` when stereo,
      # or `[M0, M1, ...]` when mono) into SPU2 Voices 22 & 23. Returns the number of 16B ADPCM blocks pushed.
      def push_interleaved(pcm : Pointer(Int16), frames : Int32) : Int32
        return 0 if !@is_open || frames <= 0 || pcm.null?

        ch = @stereo ? 2 : 1
        in_cursor = 0
        rem_frames = frames
        pushed_total = 0

        # Fast path when no leftover carry frames exist and `frames >= 112` (4 blocks = 64B SPU2 AutoDMA quantum):
        if @carry_frames == 0
          while rem_frames >= 112
            blks = (rem_frames // 28) & ~3
            blks = MAX_BATCH_BLOCKS if blks > MAX_BATCH_BLOCKS
            src_ptr = pcm + (in_cursor * ch)
            Audio.encode_adpcm_blocks(src_ptr, blks, ch, 2, @left_adpcm, @hist_buf)
            r_ptr = if @stereo
                      Audio.encode_adpcm_blocks(src_ptr + 1, blks, 2, 2, @right_adpcm, @hist_buf + 2)
                      @right_adpcm
                    else
                      Pointer(UInt8).null
                    end
            Citrine.spu_stereo_ring(5, blks, @stereo ? 1 : 0, @left_adpcm, r_ptr, @state_buf)
            @played_blocks = read_state_i32(4)
            @queued_blocks = read_state_i32(8)
            pushed_total += blks
            consumed = blks * 28
            in_cursor += consumed
            rem_frames -= consumed
          end

          if rem_frames > 0
            samples_tail = rem_frames * ch
            src_tail = pcm + (in_cursor * ch)
            k = 0
            while k < samples_tail
              @carry_pcm[k] = src_tail[k]
              k += 1
            end
            @carry_frames = rem_frames
          end
          return pushed_total
        end

        # Stitch `@carry_pcm` (`1..111` frames) with incoming `pcm` inside preallocated `@stage_pcm`
        max_stage_frames = MAX_BATCH_BLOCKS * 28
        carry_samples = @carry_frames * ch
        k = 0
        while k < carry_samples
          @stage_pcm[k] = @carry_pcm[k]
          k += 1
        end
        staged_frames = @carry_frames
        @carry_frames = 0

        while rem_frames > 0
          take = max_stage_frames - staged_frames
          take = rem_frames if rem_frames < take
          copy_samples = take * ch
          dst_s = @stage_pcm + (staged_frames * ch)
          src_s = pcm + (in_cursor * ch)
          m = 0
          while m < copy_samples
            dst_s[m] = src_s[m]
            m += 1
          end
          staged_frames += take
          in_cursor += take
          rem_frames -= take

          if staged_frames >= 112
            blks = (staged_frames // 28) & ~3
            blks = MAX_BATCH_BLOCKS if blks > MAX_BATCH_BLOCKS
            Audio.encode_adpcm_blocks(@stage_pcm, blks, ch, 2, @left_adpcm, @hist_buf)
            r_ptr = if @stereo
                      Audio.encode_adpcm_blocks(@stage_pcm + 1, blks, 2, 2, @right_adpcm, @hist_buf + 2)
                      @right_adpcm
                    else
                      Pointer(UInt8).null
                    end
            Citrine.spu_stereo_ring(5, blks, @stereo ? 1 : 0, @left_adpcm, r_ptr, @state_buf)
            @played_blocks = read_state_i32(4)
            @queued_blocks = read_state_i32(8)
            pushed_total += blks
            consumed = blks * 28
            leftover = staged_frames - consumed
            if leftover > 0
              rem_s = leftover * ch
              tail_src = @stage_pcm + (consumed * ch)
              t = 0
              while t < rem_s
                @stage_pcm[t] = tail_src[t]
                t += 1
              end
            end
            staged_frames = leftover
          end
        end

        if staged_frames > 0
          rem_s = staged_frames * ch
          t = 0
          while t < rem_s
            @carry_pcm[t] = @stage_pcm[t]
            t += 1
          end
          @carry_frames = staged_frames
        end

        pushed_total
      end

      def push_interleaved(pcm : Slice(Int16), frames : Int32 = -1) : Int32
        ch = @stereo ? 2 : 1
        avail_frames = pcm.size // ch
        eff_frames = (frames < 0 || frames > avail_frames) ? avail_frames : frames
        push_interleaved(pcm.to_unsafe, eff_frames)
      end

      def volume=(vol : Int32) : Int32
        @volume_reg = vol.clamp(0, 0x3FFF)
        if @is_open
          Citrine.spu_stereo_ring(4, @volume_reg, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        end
        @volume_reg
      end

      def pause : Nil
        return if !@is_open || @is_paused
        @is_paused = true
        Citrine.spu_stereo_ring(2, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        nil
      end

      def resume : Nil
        return if !@is_open || !@is_paused
        @is_paused = false
        Citrine.spu_stereo_ring(3, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, @state_buf)
        nil
      end

      def close : Nil
        return unless @is_open
        @is_open = false
        @is_paused = false
        Citrine.spu_stereo_ring(0, 0, 0, Pointer(UInt8).null, Pointer(UInt8).null, Pointer(UInt8).null)
        GC.free(@left_adpcm.as(Void*)) unless @left_adpcm.null?
        GC.free(@right_adpcm.as(Void*)) unless @right_adpcm.null?
        GC.free(@hist_buf.as(Void*)) unless @hist_buf.null?
        GC.free(@state_buf.as(Void*)) unless @state_buf.null?
        GC.free(@carry_pcm.as(Void*)) unless @carry_pcm.null?
        GC.free(@stage_pcm.as(Void*)) unless @stage_pcm.null?
        @left_adpcm = Pointer(UInt8).null
        @right_adpcm = Pointer(UInt8).null
        @hist_buf = Pointer(Int32).null
        @state_buf = Pointer(UInt8).null
        @carry_pcm = Pointer(Int16).null
        @stage_pcm = Pointer(Int16).null
        nil
      end
    end
  end

  # Module-level aliases
  alias Sound = Audio::Sound
  alias PcmStream = Audio::PcmStream
  alias AudioBus = Audio::Bus
  alias RepeatMode = Audio::RepeatMode
end

# Top-level convenience aliases
alias Sound = Citrine::Audio::Sound
alias PcmStream = Citrine::Audio::PcmStream
alias AudioBus = Citrine::Audio::Bus
alias RepeatMode = Citrine::Audio::RepeatMode
