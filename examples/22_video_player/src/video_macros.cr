# ==============================================================================
# Custom Compile-Time DVD Video Macros for `22_video_player`
# ==============================================================================
# Powered by general-purpose `citrine tools` (`{{ run("tools/pack_video.cr", ...) }}`).

# Queues a video file (MP4, MKV, WEBM, MOV, AVI) for DVD `CVF2` streaming,
# automatic embedded/sidecar subtitle extraction, chapter indexing, and poster baking.
macro add_video(video_path, title = "")
  {{ run("tools/pack_video.cr", "add_video", video_path, title) }}
end

# Recursively scans a directory for video files and queues them within the DVD budget.
macro add_video_folder(folder_path)
  {{ run("tools/pack_video.cr", "add_folder", folder_path) }}
end

# Transcodes all queued videos to `CVF2` loose DVD extents, extracts `.csub` subtitle tracks
# preserving their actual stream `title` metadata, bakes a `CBF2` Unicode font covering all
# subtitle & UI glyphs, and emits `VIDEO_COUNT`, `CATALOG_BIN_PATH`, and `UI_FONT_PATH`.
macro build_video_disc!(max_disc_mb = 3500)
  {{ run("tools/pack_video.cr", "finalize", max_disc_mb) }}
end
