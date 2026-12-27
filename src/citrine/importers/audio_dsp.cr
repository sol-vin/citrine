module Citrine
  module Importers
    # Generic floating-point studio DSP audio processor for offline SPU2 `.vag` and `.cas` asset conditioning.
    # Implements Audio EQ Cookbook biquad filters, N-band parametric EQs, waveshaping overdrive/distortion,
    # Schroeder-Freeverb room reverberation, sidechain ducking compression, and RMS amplitude envelope extraction.
    module AudioDsp
      abstract class Processor
        abstract def process!(samples : Array(Float32), sample_rate : Int32) : Nil
      end

      # Standard second-order IIR biquad filter (Direct Form II Transposed).
      class Biquad < Processor
        property b0 : Float64
        property b1 : Float64
        property b2 : Float64
        property a1 : Float64
        property a2 : Float64

        def initialize(@b0 : Float64, @b1 : Float64, @b2 : Float64, @a1 : Float64, @a2 : Float64)
        end

        def self.lowpass(cutoff_hz : Number, q : Number = 0.7071, sample_rate : Int32 = 24000) : Biquad
          fc = cutoff_hz.to_f64.clamp(20.0, sample_rate.to_f64 * 0.485)
          qf = q.to_f64.clamp(0.1, 12.0)
          w0 = 2.0 * ::Math::PI * fc / sample_rate.to_f64
          cos_w0 = ::Math.cos(w0)
          sin_w0 = ::Math.sin(w0)
          alpha = sin_w0 / (2.0 * qf)

          a0 = 1.0 + alpha
          b0 = ((1.0 - cos_w0) * 0.5) / a0
          b1 = (1.0 - cos_w0) / a0
          b2 = b0
          a1 = (-2.0 * cos_w0) / a0
          a2 = (1.0 - alpha) / a0
          new(b0, b1, b2, a1, a2)
        end

        def self.highpass(cutoff_hz : Number, q : Number = 0.7071, sample_rate : Int32 = 24000) : Biquad
          fc = cutoff_hz.to_f64.clamp(20.0, sample_rate.to_f64 * 0.485)
          qf = q.to_f64.clamp(0.1, 12.0)
          w0 = 2.0 * ::Math::PI * fc / sample_rate.to_f64
          cos_w0 = ::Math.cos(w0)
          sin_w0 = ::Math.sin(w0)
          alpha = sin_w0 / (2.0 * qf)

          a0 = 1.0 + alpha
          b0 = ((1.0 + cos_w0) * 0.5) / a0
          b1 = -(1.0 + cos_w0) / a0
          b2 = b0
          a1 = (-2.0 * cos_w0) / a0
          a2 = (1.0 - alpha) / a0
          new(b0, b1, b2, a1, a2)
        end

        def self.peaking_eq(freq_hz : Number, gain_db : Number, q : Number = 1.414, sample_rate : Int32 = 24000) : Biquad
          nyquist_limit = sample_rate.to_f64 * 0.485
          if freq_hz.to_f64 >= nyquist_limit
            return high_shelf(nyquist_limit * 0.92, gain_db, sample_rate)
          end
          fc = freq_hz.to_f64.clamp(20.0, nyquist_limit)
          qf = q.to_f64.clamp(0.15, 16.0)
          amp = 10.0 ** (gain_db.to_f64 / 40.0)
          w0 = 2.0 * ::Math::PI * fc / sample_rate.to_f64
          cos_w0 = ::Math.cos(w0)
          sin_w0 = ::Math.sin(w0)
          alpha = sin_w0 / (2.0 * qf)

          a0 = 1.0 + alpha / amp
          b0 = (1.0 + alpha * amp) / a0
          b1 = (-2.0 * cos_w0) / a0
          b2 = (1.0 - alpha * amp) / a0
          a1 = (-2.0 * cos_w0) / a0
          a2 = (1.0 - alpha / amp) / a0
          new(b0, b1, b2, a1, a2)
        end

        def self.high_shelf(freq_hz : Number, gain_db : Number, sample_rate : Int32 = 24000) : Biquad
          fc = freq_hz.to_f64.clamp(40.0, sample_rate.to_f64 * 0.485)
          amp = 10.0 ** (gain_db.to_f64 / 40.0)
          w0 = 2.0 * ::Math::PI * fc / sample_rate.to_f64
          cos_w0 = ::Math.cos(w0)
          sin_w0 = ::Math.sin(w0)
          alpha = sin_w0 * 0.5 * ::Math.sqrt(2.0)
          two_sqrt_a_alpha = 2.0 * ::Math.sqrt(amp) * alpha

          a0 = (amp + 1.0) - (amp - 1.0) * cos_w0 + two_sqrt_a_alpha
          b0 = (amp * ((amp + 1.0) + (amp - 1.0) * cos_w0 + two_sqrt_a_alpha)) / a0
          b1 = (-2.0 * amp * ((amp - 1.0) + (amp + 1.0) * cos_w0)) / a0
          b2 = (amp * ((amp + 1.0) + (amp - 1.0) * cos_w0 - two_sqrt_a_alpha)) / a0
          a1 = (2.0 * ((amp - 1.0) - (amp + 1.0) * cos_w0)) / a0
          a2 = ((amp + 1.0) - (amp - 1.0) * cos_w0 - two_sqrt_a_alpha) / a0
          new(b0, b1, b2, a1, a2)
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          _ = sample_rate
          z1 = 0.0_f64
          z2 = 0.0_f64
          i = 0
          n = samples.size
          while i < n
            x = samples[i].to_f64
            y = @b0 * x + z1
            z1 = @b1 * x - @a1 * y + z2
            z2 = @b2 * x - @a2 * y
            samples[i] = y.to_f32
            i += 1
          end
        end
      end

      # Dynamic resonant low-pass filter recalculating coefficients at the active stream sample rate.
      class LowPassFilter < Processor
        property cutoff_hz : Float32
        property resonance : Float32

        def initialize(@cutoff_hz : Float32 = 6000.0_f32, @resonance : Float32 = 0.5_f32)
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          # Map 0..1 resonance to Q (0.5 .. 4.0, with 0.5 -> ~0.707 Butterworth)
          q = 0.5 + (@resonance.to_f64.clamp(0.0, 1.0) * 1.5)
          Biquad.lowpass(@cutoff_hz, q, sample_rate).process!(samples, sample_rate)
        end
      end

      # Multi-band graphic / parametric equalizer (supports 6-band, 10-band, or 21-band EQs).
      class MultiBandEq < Processor
        property bands : Array(Tuple(Float32, Float32)) # {freq_hz, gain_db}
        property q : Float32

        def initialize(@bands : Array(Tuple(Float32, Float32)), @q : Float32 = 2.0_f32)
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          nyquist_cap = sample_rate.to_f32 * 0.48_f32
          high_cut_accum = 0.0_f32
          high_cut_count = 0

          @bands.each do |(freq, gain_db)|
            next if gain_db.abs < 0.05_f32
            if freq >= nyquist_cap
              high_cut_accum += gain_db
              high_cut_count += 1
            else
              Biquad.peaking_eq(freq, gain_db, @q, sample_rate).process!(samples, sample_rate)
            end
          end

          if high_cut_count > 0
            avg_hi = (high_cut_accum / high_cut_count.to_f32).clamp(-24.0_f32, 18.0_f32)
            Biquad.high_shelf(nyquist_cap * 0.82_f32, avg_hi, sample_rate).process!(samples, sample_rate)
          end
        end
      end

      # Waveshaping distortion / overdrive processor (matches Godot AudioEffectDistortion modes 0..4).
      class Distortion < Processor
        enum Mode
          Clip      = 0
          Atan      = 1
          LoFi      = 2
          Overdrive = 3
          Waveshape = 4
        end

        property mode : Mode
        property pre_gain_db : Float32
        property drive : Float32
        property post_gain_db : Float32

        def initialize(
          @mode : Mode = Mode::Overdrive,
          @pre_gain_db : Float32 = 0.0_f32,
          @drive : Float32 = 0.2_f32,
          @post_gain_db : Float32 = 0.0_f32,
        )
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          _ = sample_rate
          pre_lin = (10.0 ** (@pre_gain_db.to_f64 / 20.0)).to_f32
          post_lin = (10.0 ** (@post_gain_db.to_f64 / 20.0)).to_f32
          drv = @drive.clamp(0.0_f32, 0.99_f32)
          k = (2.0_f32 * drv) / (1.0_f32 - drv + 0.0001_f32)

          i = 0
          n = samples.size
          while i < n
            x = samples[i] * pre_lin
            y = case @mode
                when Mode::Clip
                  limit = (1.0_f32 - drv * 0.85_f32).clamp(0.05_f32, 1.0_f32)
                  x.clamp(-limit, limit) / limit
                when Mode::Atan
                  amt = 1.0_f32 + drv * 12.0_f32
                  (::Math.atan(x * amt) / ::Math.atan(amt)).to_f32
                when Mode::LoFi
                  steps = (2.0_f32 ** (12.0_f32 - drv * 9.0_f32)).clamp(4.0_f32, 4096.0_f32)
                  ((x * steps).round / steps).clamp(-1.0_f32, 1.0_f32)
                when Mode::Overdrive
                  # Godot Overdrive waveshaper: (1 + k) * x / (1 + k * |x|), normalized gracefully
                  shaped = ((1.0_f32 + k) * x) / (1.0_f32 + k * x.abs)
                  ::Math.tanh(shaped.to_f64).to_f32
                else
                  ::Math.tanh((x * (1.0_f32 + drv * 8.0_f32)).to_f64).to_f32
                end
            samples[i] = y * post_lin
            i += 1
          end
        end
      end

      # Schroeder-Freeverb 8-comb + 4-allpass room reverberator scaled dynamically to any sample rate.
      class Reverb < Processor
        BASE_COMB_TUNINGS    = StaticArray[1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617]
        BASE_ALLPASS_TUNINGS = StaticArray[556, 441, 341, 225]

        property room_size : Float32
        property damping : Float32
        property wet : Float32
        property dry : Float32

        def initialize(
          @room_size : Float32 = 0.25_f32,
          @damping : Float32 = 0.35_f32,
          @wet : Float32 = 0.25_f32,
          @dry : Float32 = 0.85_f32,
        )
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          return if samples.empty? || @wet <= 0.001_f32
          sr_scale = sample_rate.to_f64 / 44100.0
          feedback = (0.70_f32 + @room_size.clamp(0.0_f32, 1.0_f32) * 0.26_f32).clamp(0.0_f32, 0.97_f32)
          damp1 = (@damping.clamp(0.0_f32, 1.0_f32) * 0.45_f32)
          damp2 = 1.0_f32 - damp1

          comb_bufs = Array(Array(Float32)).new(8) do |ci|
            len = ::Math.max(16, (BASE_COMB_TUNINGS[ci].to_f64 * sr_scale).round.to_i)
            Array(Float32).new(len, 0.0_f32)
          end
          comb_idx = StaticArray(Int32, 8).new(0)
          comb_store = StaticArray(Float32, 8).new(0.0_f32)

          ap_bufs = Array(Array(Float32)).new(4) do |ai|
            len = ::Math.max(12, (BASE_ALLPASS_TUNINGS[ai].to_f64 * sr_scale).round.to_i)
            Array(Float32).new(len, 0.0_f32)
          end
          ap_idx = StaticArray(Int32, 4).new(0)

          wet_gain = @wet * 0.22_f32
          dry_gain = @dry

          i = 0
          n = samples.size
          while i < n
            inp = samples[i]
            acc = 0.0_f32

            # 8 parallel damped feedback comb filters
            c = 0
            while c < 8
              cbuf = comb_bufs[c]
              cpos = comb_idx[c]
              delayed = cbuf[cpos]
              filt = delayed * damp2 + comb_store[c] * damp1
              comb_store[c] = filt
              cbuf[cpos] = inp + filt * feedback
              cpos += 1
              cpos = 0 if cpos >= cbuf.size
              comb_idx[c] = cpos
              acc += delayed
              c += 1
            end

            # 4 series Schroeder allpass diffusers
            out_rev = acc
            a = 0
            while a < 4
              abuf = ap_bufs[a]
              apos = ap_idx[a]
              buf_out = abuf[apos]
              abuf[apos] = out_rev + buf_out * 0.5_f32
              out_rev = buf_out - out_rev
              apos += 1
              apos = 0 if apos >= abuf.size
              ap_idx[a] = apos
              a += 1
            end

            samples[i] = inp * dry_gain + out_rev * wet_gain
            i += 1
          end
        end
      end

      # Envelope-follower dynamic compressor supporting both self-compression and sidechain ducking.
      class Compressor < Processor
        property threshold_db : Float32
        property ratio : Float32
        property attack_ms : Float32
        property release_ms : Float32
        property makeup_db : Float32

        def initialize(
          @threshold_db : Float32 = -18.0_f32,
          @ratio : Float32 = 4.0_f32,
          @attack_ms : Float32 = 5.0_f32,
          @release_ms : Float32 = 220.0_f32,
          @makeup_db : Float32 = 0.0_f32,
        )
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          process_with_sidechain!(samples, nil, sample_rate)
        end

        def process_with_sidechain!(
          target : Array(Float32),
          sidechain : Array(Float32)?,
          sample_rate : Int32,
        ) : Nil
          return if target.empty?
          sr = sample_rate.to_f64
          att_coeff = ::Math.exp(-1.0 / (::Math.max(0.2, @attack_ms.to_f64) * 0.001 * sr)).to_f32
          rel_coeff = ::Math.exp(-1.0 / (::Math.max(1.0, @release_ms.to_f64) * 0.001 * sr)).to_f32
          makeup_lin = (10.0 ** (@makeup_db.to_f64 / 20.0)).to_f32
          slope = 1.0_f32 - (1.0_f32 / ::Math.max(1.0_f32, @ratio))

          env = 0.0_f32
          det = sidechain || target
          det_len = det.size
          i = 0
          n = target.size
          while i < n
            d_abs = i < det_len ? det[i].abs : 0.0_f32
            if d_abs > env
              env = att_coeff * env + (1.0_f32 - att_coeff) * d_abs
            else
              env = rel_coeff * env + (1.0_f32 - rel_coeff) * d_abs
            end

            gain = makeup_lin
            if env > 0.00003_f32
              env_db = (20.0 * ::Math.log10(env.to_f64)).to_f32
              over_db = env_db - @threshold_db
              if over_db > 0.0_f32
                gr_db = -over_db * slope
                gain *= (10.0 ** (gr_db.to_f64 / 20.0)).to_f32
              end
            end

            target[i] = target[i] * gain
            i += 1
          end
        end
      end

      # Composable DSP chain applied sequentially to a floating-point PCM buffer.
      class Chain
        getter processors : Array(Processor)

        def initialize(@processors : Array(Processor) = [] of Processor)
        end

        def add(proc : Processor) : self
          @processors << proc
          self
        end

        def process!(samples : Array(Float32), sample_rate : Int32) : Nil
          @processors.each(&.process!(samples, sample_rate))
        end
      end

      def self.pcm_i16_to_f32(pcm : Array(Int16)) : Array(Float32)
        out = Array(Float32).new(pcm.size)
        scale = 1.0_f32 / 32768.0_f32
        pcm.each { |s| out << (s.to_f32 * scale) }
        out
      end

      # Converts normalized Float32 PCM back to 16-bit signed PCM with soft-knee peak limiting above 0.92.
      def self.pcm_f32_to_i16(samples : Array(Float32)) : Array(Int16)
        out = Array(Int16).new(samples.size)
        samples.each do |x|
          limited = if x.abs <= 0.90_f32
                      x
                    else
                      sign = x < 0.0_f32 ? -1.0_f32 : 1.0_f32
                      excess = x.abs - 0.90_f32
                      sign * (0.90_f32 + 0.10_f32 * ::Math.tanh((excess * 10.0_f32).to_f64).to_f32)
                    end
          out << (limited * 32767.0_f32).round.clamp(-32768.0_f32, 32767.0_f32).to_i16
        end
        out
      end

      # Extracts a normalized [0.0..1.0] RMS amplitude envelope at `envelope_hz` frames/sec
      # suitable for lip-sync / audio-reactive `.CSEQ` tracks.
      def self.extract_rms_envelope(
        samples : Array(Float32),
        sample_rate : Int32,
        envelope_hz : Float32 = 30.0_f32,
        peak_reference : Float32 = 0.28_f32,
      ) : Tuple(Array(Float32), Array(Float32))
        times = [] of Float32
        values = [] of Float32
        return {times, values} if samples.empty? || sample_rate <= 0

        window = ::Math.max(1, (sample_rate.to_f32 / envelope_hz).round.to_i)
        ref = ::Math.max(0.01_f32, peak_reference)
        pos = 0
        n = samples.size
        while pos < n
          fin = ::Math.min(n, pos + window)
          sum_sq = 0.0_f64
          k = pos
          while k < fin
            v = samples[k].to_f64
            sum_sq += v * v
            k += 1
          end
          rms = ::Math.sqrt(sum_sq / (fin - pos).to_f64).to_f32
          norm = (rms / ref).clamp(0.0_f32, 1.0_f32)
          times << (pos.to_f32 / sample_rate.to_f32)
          values << norm
          pos += window
        end
        {times, values}
      end
    end
  end
end
