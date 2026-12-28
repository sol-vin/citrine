# PS2 GS TEXA (0x3B) PSMCT16 Alpha Expansion, >1 GiB UDF Extents, and CVF2 DVD Streaming

## Decided
- **`CVF2` Video & Audio Format**: Upgraded PS2 FMV streaming from fixed-stride `PSMT8` + per-frame mono ADPCM (`CVF1`) to variable-sector `PSMCT16` (`RGB5551`) with sub-LSB 4x4 Bayer dithering (`(c8 * 31 + bayer_thresh) // 255` so `0 -> 0` and `255 -> 31` stay noiseless), R5900 SWAR 4x4 block + temporal P-frame delta compression (`Citrine_VideoDecodeCvf2`), 32-sector zero-copy `CMD_CDVD_READ_BULK` SIF1 DMA, and a continuous True Stereo SPU2 ADPCM hardware ring buffer (`0x0C000` Left / `0x10000` Right on Voices 22 & 23) driven by Voice 22 `SD_VA_NAX` hardware sample-clock timing.
- **GS `TEXA` (`0x3B`) Initialization**: Always program GS register `TEXA` (`0x3B`) to `TA0 = 0x00, AEM = 0, TA1 = 0x80` (`lo32 = 0, hi32 = 0x80`) in `gs_tex_upload_rect` and `Citrine_DrawTexture` (`src/citrine/iso/subroutines/gs_textures.cr`).
- **Multi-Gigabyte DVD Files**: Split UDF Bridge `short_ad` extents at `MAX_SHORT_AD_BYTES = 0x3FFF_F800` (`< 1 GiB`) so ECMA-167 bits `30..31` stay `00` (recorded & allocated), check `sz != -1 && sz != -2` in `File.file?` for `2..4 GiB` unsigned sizes, and use sector-addressed `Citrine.read_file_sectors` instead of signed byte-offset `Citrine_FsReadChunk`.
- **Subtitle Stream Metadata**: Read the actual subtitle stream `tags.title` / `name` metadata into `SubtitleStreamInfo#display_label` and embed it directly inside `.csub` (`CSUB` v1) and `CVID` catalogs rather than synthesizing generic ISO language codes when a track title exists.

## Tried and ruled out
- **Simple `r8 >> 3` truncation + signed `-4..+3` Bayer offset for `PSMCT16`**: Introduced systematic brightness bias at high intensities and dither noise on pure-black letterbox bars (`0`), hurting both PSNR and temporal `SKIP`/`FLAT` compression. Classic thresholded `(c8 * 31 + bayer_thresh) // 255` (`8..248`) boosted `CVF2` PSNR above 37–45 dB while keeping black bars solid `0`.
- **Relying on default GS reset state for `PSMCT16` alpha**: At GS reset, `TEXA` (`0x3B`) is `0x00000000_00000000` (`TA1 = 0x00`), which causes every `PSMCT16` texel (`A = 1`) drawn with `TCC = 1` and `ABE = 1` to expand to `Alpha = 0` (completely invisible over `Color::Black`).

## Watch out
- **`VideoStream` is defined in two places**: `StdlibPrelude.video_stream_def` (`src/citrine/compiler/stdlib_prelude.cr`) is injected by the PS2 bytecode compiler, while `src/stubs/citrine/video.cr` is used on host Crystal. Both must be updated in lockstep, using concrete PS2 VM parameter types (`Int32`/`Float32`) inside `StdlibPrelude`.
- **2-byte payload alignment on MIPS R5900**: `CVF2` `FLAT` blocks are 2 bytes, so `data_ptr` in `Citrine_VideoDecodeCvf2` is only 2-byte aligned; always read compressed payload words with `lhu` pairs (never `lw`) to avoid `AdEL` alignment exceptions on PS2 hardware.
- **Crystal `sprintf` unsigned integers**: Crystal's `sprintf` does not support `%u` (raises `Malformed format string - %'u'`); always use `%d` for `UInt32`/`UInt64` formatting in compile-time `citrine/tools` scripts.
