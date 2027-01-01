# ==============================================================================
# Basic 93 — C-ABI 2-Operator FM Synthesizer -> SPU2 `Audio::PcmStream`
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Real-time 60 FPS PlayStation 2 GS + SPU2 audio showcase:
#   - Compiles a 2-operator stereo FM synthesizer in C17 (`c_src/fm_voice.c`)
#   - Streams 22,050 Hz stereo `Int16` PCM through `Citrine::Audio::PcmStream`
#     onto SPU2 Voices 22 & 23 with hardware `Citrine_EncodeAdpcmBlocks`
#   - Renders a live 60 FPS GS waveform oscilloscope with zero per-frame heap leaks!

require "citrine"
require "citrine/audio"

@[Link(sources: ["c_src/fm_voice.c"], cflags: "-O2 -I c_src")]
lib LibFmSynth
  struct FmVoice
    carrier_phase : UInt32
    mod_phase : UInt32
    carrier_inc : UInt32
    mod_inc : UInt32
    mod_index : Float32
    env : Float32
    env_decay : Float32
    pan_l : Float32
    pan_r : Float32
  end

  fun trigger = fm_voice_trigger(v : FmVoice*, freq_hz : Float32, sample_rate : Float32, mod_ratio : Float32, mod_index : Float32, pan : Float32) : Void
  fun render_stereo = fm_voice_render_stereo(v : FmVoice*, out_interleaved : Int16*, frames : Int32) : Int32
end

SAMPLE_RATE = 22_050
MAX_FRAMES  = 48 * 28

notes_hz = StaticArray[220.0_f32, 261.63_f32, 329.63_f32, 392.0_f32, 440.0_f32, 523.25_f32]
voice = LibFmSynth::FmVoice.new
LibFmSynth.trigger(pointerof(voice), notes_hz[0], SAMPLE_RATE.to_f32, 2.0_f32, 2.4_f32, -0.25_f32)

pcm_buf = Pointer(Int16).malloc(MAX_FRAMES * 2)
stream = Citrine::Audio::PcmStream.open(SAMPLE_RATE, stereo: true, volume: 0x3400)

# Prime 14 stereo ADPCM blocks (392 frames = ~17.8 ms) and log hardware telemetry
prime_frames = 14 * 28
prime_peak = LibFmSynth.render_stereo(pointerof(voice), pcm_buf, prime_frames)
pushed0 = stream.push_interleaved(pcm_buf, prime_frames)

puts "[93_c_abi_spu2_pcm_synth_stream] rate=#{stream.sample_rate} stereo=#{stream.stereo?} pitch=#{stream.pitch_reg} pushed=#{pushed0} peak_pos=#{prime_peak > 4000}"

Citrine.init_window(640, 448, "93 // C-ABI FM Synth -> SPU2 PcmStream")
Citrine.set_target_fps(60)

frame_no = 0
note_idx = 0
last_render_frames = prime_frames

while Citrine.window_open?
  frame_no += 1

  if (frame_no % 24) == 0 || Citrine.button_pressed?(0, Citrine::Button::CROSS)
    note_idx = (note_idx + 1) % 6
    pan = ((note_idx % 2) == 0) ? -0.35_f32 : 0.35_f32
    LibFmSynth.trigger(pointerof(voice), notes_hz[note_idx], SAMPLE_RATE.to_f32, 2.0_f32, 2.6_f32, pan)
  end

  need = stream.needed_frames(36)
  if need > 0
    gen = need <= MAX_FRAMES ? need : MAX_FRAMES
    LibFmSynth.render_stereo(pointerof(voice), pcm_buf, gen)
    stream.push_interleaved(pcm_buf, gen)
    last_render_frames = gen
  end

  Citrine.begin_drawing
  Citrine.clear_background(Citrine::Color.new(12_u8, 16_u8, 26_u8, 255_u8))
  Citrine.draw_text("93 // C-ABI 2-OP FM SYNTH -> SPU2 VOICES 22 & 23", 28, 24, 16, Citrine::Color::GOLD)
  Citrine.draw_text("22,050 Hz Stereo Int16 PCM -> R5900 Filter-1 ADPCM Ring (Cross: Next Note)", 28, 48, 12, Citrine::Color::LIGHT_GRAY)
  Citrine.draw_line(28, 236, 612, 236, Citrine::Color.new(40_u8, 56_u8, 82_u8, 255_u8))

  # Draw live stereo oscilloscope from `pcm_buf`
  vis_count = last_render_frames < 146 ? last_render_frames : 146
  s = 0
  while s + 1 < vis_count
    x0 = 28 + (s * 4)
    x1 = x0 + 4
    y0 = 236 - (pcm_buf[s * 2].to_i32 // 220)
    y1 = 236 - (pcm_buf[(s + 1) * 2].to_i32 // 220)
    Citrine.draw_line(x0, y0, x1, y1, Citrine::Color::SKY_BLUE)
    s += 1
  end

  Citrine.draw_text("Played ADPCM Blocks: #{stream.played_blocks}  |  Queued: #{stream.queued_blocks}", 28, 396, 12, Citrine::Color::WHITE)
  Citrine.end_drawing
end

stream.close
GC.free(pcm_buf.as(Void*))
Citrine.close_window
