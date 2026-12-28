# ==============================================================================
# Custom Compile-Time Music Macros for `10_cd_player` ONLY
# ==============================================================================
# Powered by general-purpose `citrine tools` (`{{ run("tools/pack_music.cr", ...) }}`).
# Core Citrine contains zero album-specific DSL couplings!

# Adds an album directory (or nested artist folder) containing MP3/OGG/FLAC/WAV tracks + cover art.
macro add_album(folder_path, title = "", artist = "", rate = 0)
  {{ run("tools/pack_music.cr", "add_album", folder_path, title, artist, rate) }}
end

# Adds a custom mix album assembled from individual audio file paths.
macro add_tracks(album_title, artist, *audio_paths)
  {{ run("tools/pack_music.cr", "add_tracks", album_title, artist, *audio_paths) }}
end

# Scans a root directory (or semicolon-separated list of directories) and packs as many albums
# as fit within `max_disc_mb` (default 4,320 MiB single-layer PS2 DVD-ROM) at `rate` Hz Stereo.
macro add_collection(root_folder, max_disc_mb = 4320, rate = 24000, limit = 0, shuffle_seed = 0)
  {{ run("tools/pack_music.cr", "add_collection", root_folder, max_disc_mb, rate, limit, shuffle_seed) }}
end

# Finalizes all queued albums/collections, transcodes audio & cover art, bakes the Unicode `CBF2` font
# covering all UTF-8 / Japanese metadata on the disc, and emits `ALBUM_COUNT` & `LIBRARY_BIN_PATH`.
macro build_music_disc!
  {{ run("tools/pack_music.cr", "finalize") }}
end
