// =============================================================================
// Citrine Web Studio — 24-Example & CC0 Starter Asset Library Bundler
// =============================================================================
// Scans `Z:\citrine\examples\01..24` and `Z:\citrine\assets\cc0_library`:
//   - Strictly enforces ZERO external references outside `Z:\citrine`
//   - Embeds all `.cr` / `.txt` / `.mtl` text sources in `examples_catalog.generated.js`
//   - Stages binary media files ONCE (deduplicated by SHA-256) into `<outDir>/media/`
//     so they are fetched lazily on demand when a user opens a media example or
//     picks an item from the `[ + CC0 ASSET LIBRARY ]` modal!
//   - Applies lean 2-item default presets to viewer examples (`10_cd_player`,
//     `22_video_player`, `23_model_viewer`, `24_font_explorer`) so browser `.ISO`
//     builds stay fast and lightweight while exposing optional full-album / extra
//     pack mounts on demand.
// =============================================================================

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const outWebDir = path.resolve(process.argv[2] || path.join(repoRoot, 'web'));
const mediaOutDir = path.join(outWebDir, 'media');
const jsOutDir = path.join(outWebDir, 'js');

fs.mkdirSync(mediaOutDir, { recursive: true });
fs.mkdirSync(jsOutDir, { recursive: true });

const TEXT_EXTS = new Set(['.cr', '.yml', '.yaml', '.txt', '.md', '.mtl', '.srt']);
const SKIP_EXTS = new Set(['.cbc', '.cbcsym', '.elf', '.iso', '.exe', '.dll', '.pdb', '.o', '.a', '.lib', '.stamp']);

const EXAMPLE_META = {
  '01_hello_world': { title: '01 · Hello PlayStation 2', tier: 'Fundamentals', summary: '640x448 GS double-buffered window, frame counter & blinking live indicator.' },
  '02_shapes_and_text': { title: '02 · 2D Shapes & Typography', tier: 'Fundamentals', summary: 'Hardware GS primitives, palette cycling & diagnostic HUD overlay.' },
  '03_entity_fibers': { title: '03 · Cooperative Entity Fibers', tier: 'Concurrency & VM', summary: 'Zero-GC cooperative Crystal Fiber entity coroutines @ 60 FPS.' },
  '04_safety_and_panic': { title: '04 · Hardware Panic & Canaries', tier: 'Fundamentals', summary: 'SPRAM canary guards & PS2 blue-screen exception handler test.' },
  '05_rng_logo_stress': { title: '05 · 128-Sprite GS DMA Stress', tier: 'Fundamentals', summary: 'Zero-churn 128 bouncing objects over DMA Channel 2 (GIF).' },
  '06_dvd_bounce': { title: '06 · Classic DVD Trail Bounce', tier: 'Fundamentals', summary: 'DualShock 2 velocity control & ring-buffered motion trails.' },
  '07_primitives_2d_3d': { title: '07 · Hybrid 2D + 3D Camera', tier: '3D & Graphics', summary: 'Simultaneous 3D perspective orbit cube & 2D HUD telemetry.' },
  '08_controller_tester': { title: '08 · DualShock 2 Pad & Rumble', tier: 'Hardware & I/O', summary: 'Pressure-sensitive buttons, dual analog sticks & actuator motors.' },
  '09_concurrency_showcase': { title: '09 · CSP Channels & Fibers', tier: 'Concurrency & VM', summary: 'Typed Crystal Channel(T) message passing across PS2 fibers.' },
  '10_cd_player': { title: '10 · Moonrise Optical Music Player', tier: 'Media & Viewers', summary: 'Spotify-style SPU2 stereo ADPCM streaming, 512x512 cover art & pan-Unicode UI.' },
  '11_macro_ecs_showcase': { title: '11 · Compile-Time Macro ECS', tier: 'Concurrency & VM', summary: 'Zero-overhead Entity Component System generated via Crystal macros.' },
  '12_immediate_ui': { title: '12 · Immediate-Mode Console GUI', tier: 'Fundamentals', summary: 'Gamepad-navigable sliders, toggles, tabs & modal panels.' },
  '13_physics_and_particles': { title: '13 · 2D Physics & Particle Emitters', tier: '3D & Graphics', summary: 'Verlet integration, restitution & additive GS particle bursts.' },
  '14_creative_coding': { title: '14 · Generative Math & Lissajous', tier: '3D & Graphics', summary: 'Procedural trigonometric art & smooth HSV colorfields on GS.' },
  '15_rigid_body_physics': { title: '15 · 3D Rigid-Body Collisions', tier: '3D & Graphics', summary: 'Impulse-based 3D AABB/sphere rigid bodies & floor bounce.' },
  '16_shaders_and_postfx': { title: '16 · VU1 Shaders & GS Post-FX', tier: '3D & Graphics', summary: 'Custom VU1 microcode lighting & multi-pass GS blend post-processing.' },
  '17_inline_assembly': { title: '17 · Inline R5900 & 128-bit MMI ASM', tier: 'Hardware & I/O', summary: 'Direct Emotion Engine MIPS R5900 + SIMD MMI assembly blocks.' },
  '18_3d_models_and_materials': { title: '18 · 3D Models, UVs & Materials', tier: '3D & Graphics', summary: 'Gouraud-shaded 3D meshes, UV wrapping & dynamic lighting.' },
  '19_memory_card_save_manager': { title: '19 · PS2 Memory Card Save Manager', tier: 'Hardware & I/O', summary: 'mc0:/mc1: save slots, CRC integrity & structured save serialization.' },
  '20_crystal_vanguard_shmup': { title: '20 · Crystal Vanguard Arcade Shmup', tier: 'Games & Streaming', summary: 'Vertical space shooter with SPU2 .vag laser/explosion SFX & wave AI.' },
  '21_gta_streaming_and_fmv': { title: '21 · Open-World Zone PAK & FMV', tier: 'Games & Streaming', summary: 'Zero-gap LBA zone .PAK streaming + CVF2 intro FMV playback.' },
  '22_video_player': { title: '22 · DVD Cinema CVF2 Video Player', tier: 'Media & Viewers', summary: 'CVF2 PSMCT16 Bayer video + SPU2 stereo ring + .csub subtitles.' },
  '23_model_viewer': { title: '23 · Multi-Format 3D Model Viewer', tier: 'Media & Viewers', summary: '6-format 3D disc packer (.glb/.gltf/.obj/.fbx/.dae/.stl) & Gouraud studio.' },
  '24_font_explorer': { title: '24 · Pan-Unicode & Bitmap Font Explorer', tier: 'Media & Viewers', summary: '11-format vector/CFF/WOFF/bitmap/CJK font baker & 8x loupe inspector.' },
};

const stagedByHash = new Map();

function stageBinaryAsset(absPath) {
  const realAbs = path.resolve(absPath);
  if (!realAbs.startsWith(repoRoot)) {
    throw new Error(`Refusing to stage file outside Z:\\citrine: ${realAbs}`);
  }
  const buf = fs.readFileSync(realAbs);
  // Guard against unstaged Git LFS pointer text files
  if (buf.length < 256 && buf.toString('utf8', 0, Math.min(40, buf.length)).startsWith('version https://git-lfs.github.com/spec/')) {
    throw new Error(`Git LFS pointer detected instead of binary content for ${realAbs} (run 'git lfs pull')`);
  }
  const sha = crypto.createHash('sha256').update(buf).digest('hex').slice(0, 16);
  const ext = path.extname(realAbs).toLowerCase();
  const safeBase = path.basename(realAbs, ext).replace(/[^a-zA-Z0-9._-]/g, '_').slice(0, 40);
  const mediaFile = `${safeBase}_${sha}${ext}`;
  if (!stagedByHash.has(mediaFile)) {
    fs.writeFileSync(path.join(mediaOutDir, mediaFile), buf);
    stagedByHash.set(mediaFile, buf.length);
  }
  return {
    url: `./media/${mediaFile}`,
    size: buf.length,
    sha256_16: sha,
  };
}

function walkExampleFiles(exDir) {
  const out = [];
  function rec(cur) {
    for (const ent of fs.readdirSync(cur, { withFileTypes: true })) {
      if (ent.name === '.citrine' || ent.name.startsWith('.')) continue;
      const full = path.join(cur, ent.name);
      if (ent.isDirectory()) {
        rec(full);
      } else if (ent.isFile()) {
        const ext = path.extname(ent.name).toLowerCase();
        if (SKIP_EXTS.has(ext)) continue;
        out.push(full);
      }
    }
  }
  rec(exDir);
  return out.sort();
}

const examplesDir = path.join(repoRoot, 'examples');
const exampleFolders = fs.readdirSync(examplesDir, { withFileTypes: true })
  .filter((d) => d.isDirectory() && /^\d+_/.test(d.name))
  .map((d) => d.name)
  .sort();

const catalogExamples = [];

for (const folder of exampleFolders) {
  const exRoot = path.join(examplesDir, folder);
  const allFiles = walkExampleFiles(exRoot);
  const meta = EXAMPLE_META[folder] || { title: folder, tier: 'Examples', summary: '' };

  const textFiles = {};
  const binaryAssets = [];
  const optionalAssets = [];
  const usesMacroTools = allFiles.some((f) => path.relative(exRoot, f).replace(/\\/g, '/').startsWith('tools/'));

  for (const absFile of allFiles) {
    const rel = path.relative(exRoot, absFile).replace(/\\/g, '/');
    const ext = path.extname(absFile).toLowerCase();

    // Lean default filter for viewer examples so in-browser ISO builds stay fast & compact
    let isOptionalExtra = false;
    if (folder === '10_cd_player' && rel.startsWith('album/') && ext === '.ogg') {
      // Keep Tracks 01 & 02 in default mount; put Tracks 03..13 in optional full-album mount
      const isTrack1Or2 = / - 01 | - 02 /.test(rel);
      if (!isTrack1Or2) isOptionalExtra = true;
    } else if (folder === '23_model_viewer' && rel.startsWith('models_src/') && ext !== '.txt') {
      // Keep 2 compact CC0 models (windmill.glb + chest_gold.gltf/.bin/dungeon_texture.png) by default
      const keepLean = rel === 'models_src/glb/windmill.glb' || rel.startsWith('models_src/gltf/');
      if (!keepLean) isOptionalExtra = true;
    } else if (folder === '24_font_explorer' && rel.startsWith('fonts_src/') && ext !== '.txt') {
      // Keep 3 compact CC0 formats by default (Monogram JSON, Arcade BMFont, Terminal BDF)
      const keepLean = rel.startsWith('fonts_src/monogram') ||
                       rel.startsWith('fonts_src/citrine_arcade') ||
                       rel.startsWith('fonts_src/citrine_term');
      if (!keepLean) isOptionalExtra = true;
    }

    if (TEXT_EXTS.has(ext)) {
      let content = fs.readFileSync(absFile, 'utf8');
      // Rewrite cross-example sibling relative paths into self-contained workspace paths for the Web Studio
      if (folder === '22_video_player' && rel === 'main.cr') {
        content = content.replace(
          '../21_gta_streaming_and_fmv/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm',
          'assets/videos/tv_reflection.webm'
        );
      } else if (folder === '23_model_viewer' && rel === 'main.cr') {
        content = content
          .split('\n')
          .filter((ln) => !ln.startsWith('add_model ') || ln.includes('windmill.glb') || ln.includes('chest_gold.gltf'))
          .join('\n');
      } else if (folder === '24_font_explorer' && rel === 'main.cr') {
        content = content
          .replace(/\.\.\/10_cd_player\/assets\/fonts\//g, 'assets/fonts/')
          .split('\n')
          .filter((ln) => {
            if (!ln.startsWith('add_font ')) return true;
            return ln.includes('monogram-bitfontmaker.json') ||
                   ln.includes('citrine_arcade_7px.fnt') ||
                   ln.includes('m3x6.ttf');
          })
          .join('\n');
      } else if (folder === '24_font_explorer' && rel === 'tools/pack_fonts.cr') {
        content = content.replace(
          'File.expand_path("../10_cd_player/assets/fonts", ctx.project_dir)',
          'File.join(ctx.project_dir, "assets", "fonts")'
        );
      } else if (folder === '23_model_viewer' && rel === 'tools/pack_models.cr') {
        content = content.replace(
          'File.expand_path("../10_cd_player/assets/fonts", ctx.project_dir)',
          'File.join(ctx.project_dir, "assets", "fonts")'
        );
      } else if (folder === '22_video_player' && rel === 'tools/pack_video.cr') {
        content = content.replace(
          'File.expand_path("../10_cd_player/assets/fonts", ctx.project_dir)',
          'File.join(ctx.project_dir, "assets", "fonts")'
        );
      }
      content = content
        .replace(/F:[\\/]+Game Dev[^\r\n"`']*/gi, 'assets/cc0_library')
        .replace(/C:[\\/]+(?:Windows|Users)[^\r\n"`']*/gi, 'assets/fonts');
      textFiles[rel] = content;
    } else {
      const staged = stageBinaryAsset(absFile);
      const entry = { path: rel, url: staged.url, size: staged.size, sha: staged.sha256_16 };
      if (isOptionalExtra) {
        optionalAssets.push(entry);
      } else {
        binaryAssets.push(entry);
      }
    }
  }

  // Inject shared self-contained workspace assets for examples 22, 23, 24 (reusing deduplicated staged media!)
  const sharedUiFonts = ['m3x6.ttf', 'm6x11.ttf', 'BoutiqueBitmap9x9.ttf', 'VonwaonBitmap-16px.ttf'];
  if (folder === '22_video_player' || folder === '23_model_viewer' || folder === '24_font_explorer') {
    for (const fn of sharedUiFonts) {
      const fAbs = path.join(repoRoot, 'examples', '10_cd_player', 'assets', 'fonts', fn);
      if (fs.existsSync(fAbs)) {
        const staged = stageBinaryAsset(fAbs);
        binaryAssets.push({ path: `assets/fonts/${fn}`, url: staged.url, size: staged.size, sha: staged.sha256_16 });
      }
    }
  }
  if (folder === '22_video_player') {
    const vidAbs = path.join(
      repoRoot,
      'examples',
      '21_gta_streaming_and_fmv',
      'assets',
      'original',
      'Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm'
    );
    const staged = stageBinaryAsset(vidAbs);
    binaryAssets.push({ path: 'assets/videos/tv_reflection.webm', url: staged.url, size: staged.size, sha: staged.sha256_16 });
  }

  catalogExamples.push({
    id: folder,
    title: meta.title,
    tier: meta.tier,
    summary: meta.summary,
    entry: 'main.cr',
    usesMacroTools,
    files: textFiles,
    binaryAssets,
    optionalAssets,
  });
}

// Stage CC0-1.0 Starter Asset Library (`assets/cc0_library/manifest.json`)
const cc0ManifestPath = path.join(repoRoot, 'assets', 'cc0_library', 'manifest.json');
const cc0Raw = JSON.parse(fs.readFileSync(cc0ManifestPath, 'utf8'));
const cc0Items = cc0Raw.assets.map((item) => {
  const mainAbs = path.join(repoRoot, item.path);
  const mainStaged = stageBinaryAsset(mainAbs);
  const companions = (item.companion_paths || []).map((cp) => {
    const cAbs = path.join(repoRoot, cp);
    const cStaged = stageBinaryAsset(cAbs);
    return {
      filename: path.basename(cp),
      url: cStaged.url,
      size: cStaged.size,
    };
  });
  return {
    id: item.id,
    title: item.title,
    category: item.category,
    format: item.format,
    filename: path.basename(item.path),
    targetDir: item.target_dir,
    url: mainStaged.url,
    sizeBytes: item.size_bytes,
    companions,
    author: item.author,
    pack: item.pack,
    sourceUrl: item.source_url,
    license: item.license,
    snippet: item.snippet,
  };
});

const outJsPath = path.join(jsOutDir, 'examples_catalog.generated.js');
const jsSource = `// Auto-generated by scripts/generate_web_catalog.mjs — DO NOT EDIT MANUALLY
export const CITRINE_EXAMPLES = ${JSON.stringify(catalogExamples, null, 2)};

export const CITRINE_CC0_LIBRARY = ${JSON.stringify(cc0Items, null, 2)};
`;
fs.writeFileSync(outJsPath, jsSource, 'utf8');

let totalStagedBytes = 0;
for (const sz of stagedByHash.values()) totalStagedBytes += sz;
console.log(
  `[CitrineWebCatalog] Generated ${catalogExamples.length} examples & ${cc0Items.length} CC0 starter assets ` +
  `(${stagedByHash.size} deduplicated lazy media files = ${(totalStagedBytes / (1024 * 1024)).toFixed(2)} MB).`
);
