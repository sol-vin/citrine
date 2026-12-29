# ==============================================================================
# Custom Compile-Time 3D Model Disc Macros for `23_model_viewer`
# ==============================================================================
# Powered by general-purpose `citrine tools` (`{{ run("tools/pack_models.cr", ...) }}`).
# Supports `.glb`, `.gltf` (+ `.bin`), `.obj` (+ `.mtl`), `.fbx`, `.dae` (Collada), and `.stl`.

# Queues a single 3D model file for `CBM2` + `.cbt` texture conditioning and disc packing.
macro add_model(model_path, title = "", category = "", author = "", max_tex_dim = 256)
  {{ run("tools/pack_models.cr", "add_model", model_path, title, category, author, max_tex_dim) }}
end

# Recursively scans a directory for 3D models (`.glb`, `.gltf`, `.obj`, `.fbx`, `.dae`, `.stl`)
# and queues them under `category`.
macro add_model_dir(folder_path, category = "", max_tex_dim = 256)
  {{ run("tools/pack_models.cr", "add_dir", folder_path, category, max_tex_dim) }}
end

# Scans a large 3D asset root (e.g. `F:/Game Dev/meshes`) and packs as many models + textures
# as fit within `max_disc_mb` (default 4,320 MiB single-layer PS2 DVD-ROM).
macro add_model_collection(root_folder, max_disc_mb = 4320, limit = 0, max_tex_dim = 256, shuffle_seed = 0)
  {{ run("tools/pack_models.cr", "add_collection", root_folder, max_disc_mb, limit, max_tex_dim, shuffle_seed) }}
end

# Converts all queued models + textures into cached `CBM2` / `.cbt` disc files, bakes the 3-tier
# `1:1` pan-Unicode `CBF2` UI font stack covering all model/material metadata, writes `models/catalog.bin`,
# and splices `MODEL_COUNT`, `CATALOG_BIN_PATH`, and UI font path constants into `main.cr`.
macro build_model_disc!
  {{ run("tools/pack_models.cr", "finalize") }}
end
