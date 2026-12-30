// =============================================================================
// Citrine Web Studio — Game Assets Browser & PS2 Converter (`Assets` Tab)
// =============================================================================
// Unified master-detail Game Asset Browser + embedded-FFmpeg 7.1.1 converter &
// hardware-accurate previewer for all 5 PlayStation 2 pipelines:
//   - Lists ALL asset files belonging to the active game (textures, 3D models,
//     fonts, audio, video — both binary and text-encoded formats like .obj,
//     .gltf, .dae, .fnt, .bdf, .json)
//   - Houses `+ Upload`, `CC0 Library`, and contextual `+ Extra Pack` buttons
//   - Interactive 3D orbit/UV/normal viewer, PSMT8 256-CLUT pixel inspector,
//     pan-Unicode font baker/specimen, SPU2 ADPCM WebAudio player, and CVF2
//     FMV frame scrubber
// =============================================================================

import { formatBytes } from './storage.js';

const GS_VRAM_TOTAL = 4 * 1024 * 1024;   // 4 MB GS eDRAM
const SPU2_RAM_TOTAL = 2 * 1024 * 1024;  // 2 MB SPU2 Sound RAM

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function iconForPipeline(pipeline) {
  switch (pipeline) {
    case 'texture': return 'fa-regular fa-image';
    case 'model': return 'fa-solid fa-cube';
    case 'font': return 'fa-solid fa-font';
    case 'audio': return 'fa-solid fa-volume-high';
    case 'video': return 'fa-solid fa-film';
    case 'pak': return 'fa-solid fa-box-archive';
    default: return 'fa-regular fa-file';
  }
}

export class AssetWorkbenchController {
  constructor(mountEl, callbacks) {
    this.mountEl = mountEl;
    this.cb = callbacks;
    this.currentPath = '';
    this.currentData = null;
    this.filterCategory = 'all'; // 'all' | 'texture' | 'model' | 'font' | 'audio' | 'video'
    this.searchQuery = '';
    this.showCache = false;
    this.audioCtx = null;
    this.activeAudioSource = null;
    this.orbitAnimId = 0;
    this.orbitState = {
      yaw: 0.65,
      pitch: 0.38,
      zoom: 1.0,
      autoSpin: true,
      shadeMode: 'lit',
      dragging: false,
      lastX: 0,
      lastY: 0,
    };
    this.renderShell();
  }

  renderShell() {
    const focusIcon = this.cb.getFocusIconClass ? this.cb.getFocusIconClass() : 'fa-solid fa-expand';
    this.mountEl.innerHTML = `
      <div class="assets-shell">
        <div class="subtab-bar">
          <div class="subtab-bar-group">
            <button type="button" id="assets-btn-upload" class="export-btn mini-btn icon-btn" data-wb-upload="1" title="Upload images, 3D models, fonts, audio, or video into your game's assets/">
              <i class="fa-solid fa-upload"></i>
              <span>Upload</span>
            </button>
            <button type="button" id="assets-btn-cc0" class="export-btn mini-btn icon-btn" data-wb-open-cc0="1" title="Browse &amp; import verified CC0-1.0 public domain assets with auto CREDITS.txt attribution">
              <i class="fa-solid fa-boxes-stacked"></i>
              <span>CC0 Library</span>
            </button>
            <button type="button" id="assets-btn-extras" class="export-btn mini-btn icon-btn hidden" title="Load optional full showcase media pack for this SDK example"></button>
          </div>
          <div class="subtab-bar-group">
            <input id="assets-search-input" type="text" class="compact-search" placeholder="Filter assets…" autocomplete="off" />
            <label class="wb-chk" title="Show compiled .citrine/ PS2 build cache files">
              <input type="checkbox" id="assets-chk-cache" ${this.showCache ? 'checked' : ''} />
              <span>Cache</span>
            </label>
            <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="assets" title="Toggle Assets Tab Focus Mode (Esc to exit)">
              <i class="${escHtml(focusIcon)}"></i>
            </button>
          </div>
        </div>

        <div id="assets-cat-strip" class="assets-cat-strip"></div>

        <div class="assets-master-detail">
          <div id="assets-list-pane" class="assets-list-pane" aria-label="Project Game Assets"></div>
          <div id="assets-detail-pane" class="assets-detail-pane" aria-live="polite"></div>
        </div>
      </div>
    `;

    this.catStripEl = this.mountEl.querySelector('#assets-cat-strip');
    this.listEl = this.mountEl.querySelector('#assets-list-pane');
    this.detailEl = this.mountEl.querySelector('#assets-detail-pane');
    this.btnExtrasEl = this.mountEl.querySelector('#assets-btn-extras');

    const btnUpload = this.mountEl.querySelector('#assets-btn-upload');
    if (btnUpload && this.cb.triggerUpload) {
      btnUpload.addEventListener('click', () => this.cb.triggerUpload());
    }
    const btnCc0 = this.mountEl.querySelector('#assets-btn-cc0');
    if (btnCc0 && this.cb.openCc0Modal) {
      btnCc0.addEventListener('click', () => this.cb.openCc0Modal());
    }
    if (this.btnExtrasEl && this.cb.mountOptionalExtras) {
      this.btnExtrasEl.addEventListener('click', () => this.cb.mountOptionalExtras());
    }

    const searchInput = this.mountEl.querySelector('#assets-search-input');
    searchInput.addEventListener('input', () => {
      this.searchQuery = searchInput.value;
      this.refreshAssetList(false);
    });

    const chkCache = this.mountEl.querySelector('#assets-chk-cache');
    chkCache.addEventListener('change', () => {
      this.showCache = chkCache.checked;
      this.refreshAssetList(false);
    });

    this.refreshAssetList(false);
    this.renderEmptyDetail();
  }

  stopActivePreviews() {
    if (this.orbitAnimId) {
      cancelAnimationFrame(this.orbitAnimId);
      this.orbitAnimId = 0;
    }
    this.stopAudioPlayback();
  }

  stopAudioPlayback() {
    if (this.activeAudioSource) {
      try { this.activeAudioSource.stop(); } catch (_) {}
      try { this.activeAudioSource.disconnect(); } catch (_) {}
      this.activeAudioSource = null;
    }
  }

  resetSelection() {
    this.stopActivePreviews();
    this.currentPath = '';
    this.currentData = null;
    this.refreshAssetList(false);
    this.renderEmptyDetail();
  }

  refreshAssetList(autoSelectFirst = false) {
    if (!this.listEl) return;

    // Update contextual optional extras button inside Assets tab
    if (this.btnExtrasEl && this.cb.getOptionalExtrasInfo) {
      const extInfo = this.cb.getOptionalExtrasInfo();
      if (extInfo && extInfo.available) {
        this.btnExtrasEl.innerHTML = `<i class="fa-solid fa-cloud-arrow-down"></i><span>${escHtml(extInfo.label)}</span>`;
        this.btnExtrasEl.title = extInfo.tooltip || extInfo.label;
        this.btnExtrasEl.classList.remove('hidden');
      } else {
        this.btnExtrasEl.classList.add('hidden');
      }
    }

    const rawAssets = this.cb.listGameAssets ? this.cb.listGameAssets() : [];
    const visibleBase = rawAssets.filter((a) => this.showCache || !a.isCache);

    // Compute category counts
    const counts = { all: visibleBase.length, texture: 0, model: 0, font: 0, audio: 0, video: 0 };
    for (const a of visibleBase) {
      const p = this.detectSourcePipeline(a.path);
      if (counts[p] !== undefined) counts[p]++;
    }

    const cats = [
      { id: 'all', label: 'All', count: counts.all },
      { id: 'texture', label: 'Textures', count: counts.texture },
      { id: 'model', label: '3D', count: counts.model },
      { id: 'font', label: 'Fonts', count: counts.font },
      { id: 'audio', label: 'Audio', count: counts.audio },
      { id: 'video', label: 'Video', count: counts.video },
    ];

    this.catStripEl.innerHTML = `
      <div class="subtab-bar-group">
        ${cats
          .map(
            (c) =>
              `<button type="button" class="export-btn mini-btn ${this.filterCategory === c.id ? 'active' : ''}" data-asset-cat="${c.id}">${c.label} (${c.count})</button>`
          )
          .join('')}
      </div>
      <span class="wb-meta">${visibleBase.length} game asset(s)</span>
    `;

    this.catStripEl.querySelectorAll('[data-asset-cat]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.filterCategory = btn.dataset.assetCat;
        this.refreshAssetList(false);
      });
    });

    const q = this.searchQuery.trim().toLowerCase();
    const filtered = visibleBase.filter((a) => {
      if (this.filterCategory !== 'all' && this.detectSourcePipeline(a.path) !== this.filterCategory) {
        return false;
      }
      if (q && !a.path.toLowerCase().includes(q)) return false;
      return true;
    });

    if (this.currentPath && !rawAssets.some((a) => a.path === this.currentPath)) {
      this.currentPath = '';
      this.currentData = null;
      this.renderEmptyDetail();
    }

    if (filtered.length === 0) {
      this.listEl.innerHTML = `
        <div class="docs-nav-hint">
          ${
            visibleBase.length === 0
              ? 'No media or 3D/font assets in this project yet. Click <strong>Upload</strong> or <strong>CC0 Library</strong> above to add game assets.'
              : 'No assets match the current filter.'
          }
        </div>
      `;
      if (visibleBase.length === 0 && !this.currentPath) {
        this.renderEmptyDetail();
      }
      return;
    }

    this.listEl.innerHTML = filtered
      .map((a) => {
        const pipe = this.detectSourcePipeline(a.path);
        const active = a.path === this.currentPath ? 'active' : '';
        return `
          <div class="asset-row ${active}" data-asset-path="${escHtml(a.path)}" title="${escHtml(a.path)} (${formatBytes(a.size)})">
            <div class="asset-row-left">
              <i class="${iconForPipeline(pipe)}"></i>
              <span class="asset-row-name">${escHtml(a.path)}</span>
            </div>
            <div class="asset-row-meta">
              <span>${formatBytes(a.size)}</span>
              <button type="button" class="ftree-act-btn" data-del-asset="${escHtml(a.path)}" title="Remove ${escHtml(a.path)} from workspace">
                <i class="fa-solid fa-trash-can"></i>
              </button>
            </div>
          </div>
        `;
      })
      .join('');

    this.listEl.querySelectorAll('[data-asset-path]').forEach((row) => {
      row.addEventListener('click', (e) => {
        const delBtn = e.target.closest('[data-del-asset]');
        if (delBtn) {
          e.stopPropagation();
          if (this.cb.deleteAsset) this.cb.deleteAsset(delBtn.dataset.delAsset);
          return;
        }
        this.openAsset(row.dataset.assetPath);
      });
    });

    if (autoSelectFirst && !this.currentPath && filtered.length > 0) {
      this.openAsset(filtered[0].path);
    }
  }

  renderEmptyDetail() {
    this.stopActivePreviews();
    if (!this.detailEl) return;
    const allAssets = this.cb.listGameAssets ? this.cb.listGameAssets().filter((a) => !a.isCache) : [];
    this.detailEl.innerHTML = `
      <div class="wb-empty-card">
        <h3><i class="fa-solid fa-cubes"></i> PlayStation 2 Asset Inspector &amp; Converter</h3>
        <p>${
          allAssets.length > 0
            ? `Select any of the <strong>${allAssets.length}</strong> game assets listed above to preview and convert client-side via statically embedded FFmpeg 7.1.1.`
            : 'This game currently uses pure procedural graphics/code. Click <strong>Upload</strong> or <strong>CC0 Library</strong> above to add textures, 3D models, fonts, SFX, music, or video.'
        }</p>
        <div class="wb-pipeline-pills">
          <span title="PSMT8 256-CLUT, PSMCT16 &amp; PSMCT32 GS textures"><strong>.CBT</strong> Textures</span>
          <span title="glTF, GLB, OBJ, FBX, DAE &amp; STL 3D meshes"><strong>.CBM</strong> 3D Models</span>
          <span title="TTF, OTF, WOFF, BDF, BMFont &amp; Unifont pan-Unicode atlases"><strong>.CBF</strong> Fonts</span>
          <span title="SPU2 4-bit ADPCM RAM SFX &amp; stereo optical streams"><strong>.VAG / .CAS</strong> Audio</span>
          <span title="PS2 optical disc FMV video streams"><strong>.CVF</strong> Video</span>
        </div>
      </div>
    `;
  }

  async openAsset(relPath, options = {}) {
    this.stopActivePreviews();
    this.currentPath = relPath;
    if (relPath.startsWith('.citrine/') && !this.showCache) {
      this.showCache = true;
      const chk = this.mountEl.querySelector('#assets-chk-cache');
      if (chk) chk.checked = true;
    }
    this.refreshAssetList(false);
    this.detailEl.innerHTML = `<div class="wb-loading"><i class="fa-solid fa-circle-notch fa-spin"></i> Inspecting <code>${escHtml(relPath)}</code>…</div>`;

    try {
      const info = await this.cb.inspectAsset(relPath, options);
      if (!info || !info.ok) {
        this.detailEl.innerHTML = `<div class="wb-error"><strong>Asset Inspection Error:</strong> ${escHtml((info && info.error) || 'Unknown error')}</div>`;
        return;
      }
      this.currentData = info;
      this.renderAssetInspector(relPath, info);
    } catch (err) {
      this.detailEl.innerHTML = `<div class="wb-error"><strong>Exception:</strong> ${escHtml(err && err.message ? err.message : String(err))}</div>`;
    }
  }

  detectSourcePipeline(relPath) {
    const ext = (relPath.includes('.') ? relPath.slice(relPath.lastIndexOf('.')) : '').toLowerCase();
    if (['.png', '.jpg', '.jpeg', '.bmp', '.tga', '.webp', '.gif', '.cbt'].includes(ext)) return 'texture';
    if (['.glb', '.gltf', '.obj', '.mtl', '.fbx', '.dae', '.stl', '.cbm'].includes(ext)) return 'model';
    if (['.ttf', '.ttc', '.otf', '.otc', '.woff', '.woff2', '.fnt', '.bdf', '.hex', '.json', '.cbf'].includes(ext)) return 'font';
    if (['.wav', '.mp3', '.ogg', '.flac', '.aac', '.m4a', '.opus', '.vag', '.cas', '.raw'].includes(ext)) return 'audio';
    if (['.mp4', '.webm', '.mkv', '.mov', '.avi', '.cvf', '.pss'].includes(ext)) return 'video';
    if (ext === '.pak') return 'pak';
    return 'generic';
  }

  snippetForPath(relPath, type) {
    const vfsPath = relPath.replace(/^assets\//, '');
    const pipeline = this.detectSourcePipeline(relPath);
    let effType = type;
    if (!effType || effType === 'media_probe' || effType === 'generic' || effType === 'unknown') {
      effType = pipeline;
    }
    if (effType === 'audio') {
      const audKindEl = this.detailEl ? this.detailEl.querySelector('#wb-aud-kind') : null;
      if (audKindEl && audKindEl.value === 'vag') {
        effType = 'vag';
      } else if (/\.vag$/i.test(relPath)) {
        effType = 'vag';
      } else if (!audKindEl && /\.wav$/i.test(relPath) && !/music|album|bgm|ost/i.test(relPath)) {
        effType = 'vag';
      } else {
        effType = 'cas';
      }
    }
    switch (effType) {
      case 'cbt':
      case 'source_image':
      case 'texture':
        return `tex = Citrine::Texture.load("${vfsPath}")\nCitrine.draw_texture(tex, 64, 64, Citrine::Color::WHITE)`;
      case 'cbm':
      case 'model':
        return `model = Citrine::Model.load("${vfsPath}")\nCitrine.draw_model(model, Citrine::Vector3.new(0.0_f32, 0.0_f32, 0.0_f32), 1.0_f32, Citrine::Color::WHITE)`;
      case 'cbf':
      case 'font':
        return `font = Citrine::Font.load("${vfsPath}", true)\nCitrine.draw_text_ex(font, "Hello PlayStation 2!", 32, 32, font.size, 0, Citrine::Color::RAYWHITE)`;
      case 'vag':
        return `sfx = Citrine::Sound.load("${vfsPath}")\nCitrine.play_sound(sfx)`;
      case 'cas':
        return `music = Citrine::Music.load("${vfsPath}")\nCitrine.play_music_stream(music)`;
      case 'cvf':
      case 'cvf1':
      case 'cvf2':
      case 'video':
        return `video = Citrine::Video.load("${vfsPath}")\nvideo.play\n# Inside your game loop:\n# video.update(Citrine.get_frame_time)\n# video.draw(0, 0, 640, 448)`;
      case 'ccol':
        return `require "citrine/collision3d"\nworld = Citrine::Collision3D::CollisionWorld3D.load("${vfsPath}")`;
      default:
        return `# Asset: ${relPath}`;
    }
  }

  renderConversionToolbar(relPath, pipeline) {
    const isCompiledPs2 = /\.(cbt|cbm|cbf|vag|cas|cvf|pss|pak)$/i.test(relPath);
    if (pipeline === 'texture') {
      return `
        <div class="wb-convert-bar">
          <label title="Target GS pixel storage format">Format
            <select id="wb-tex-fmt" class="select-control compact-select">
              <option value="psmt8" selected>PSMT8 (8-bit CLUT)</option>
              <option value="psmct16">PSMCT16 (16-bit)</option>
              <option value="psmct32">PSMCT32 (32-bit)</option>
            </select>
          </label>
          <label title="Maximum power-of-two GS dimension">POT
            <select id="wb-tex-dim" class="select-control compact-select">
              <option value="64">64 px</option>
              <option value="128">128 px</option>
              <option value="256" selected>256 px</option>
              <option value="512">512 px</option>
            </select>
          </label>
          <label title="Aspect fit policy">Fit
            <select id="wb-tex-fit" class="select-control compact-select">
              <option value="stretch" selected>POT Stretch</option>
              <option value="contain_pad">Contain &amp; Pad</option>
            </select>
          </label>
          <label class="wb-chk"><input type="checkbox" id="wb-tex-nearest" /> Nearest</label>
          <button type="button" id="wb-btn-convert" class="export-btn mini-btn export-btn-primary">${isCompiledPs2 ? 'Re-Bake .CBT' : 'Convert → .CBT'}</button>
          <button type="button" id="wb-btn-snippet" class="export-btn mini-btn icon-btn" title="Copy Crystal load snippet"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      `;
    }
    if (pipeline === 'model') {
      return `
        <div class="wb-convert-bar">
          <label title="Maximum power-of-two dimension for embedded material textures">Tex POT
            <select id="wb-mdl-texdim" class="select-control compact-select">
              <option value="128">128 px</option>
              <option value="256" selected>256 px</option>
              <option value="512">512 px</option>
            </select>
          </label>
          <button type="button" id="wb-btn-convert" class="export-btn mini-btn export-btn-primary">${isCompiledPs2 ? 'Re-Pack .CBM' : 'Convert → .CBM + .CBT'}</button>
          <button type="button" id="wb-btn-snippet" class="export-btn mini-btn icon-btn" title="Copy Crystal load snippet"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      `;
    }
    if (pipeline === 'font') {
      return `
        <div class="wb-convert-bar">
          <label title="Pixel height (0 = auto-detect native bitmap pixel grid)">Px
            <input type="number" id="wb-fnt-pt" class="wb-num-input" value="16" min="0" max="64" />
          </label>
          <label title="Unicode character set coverage">Tier
            <select id="wb-fnt-tier" class="select-control compact-select">
              <option value="ascii">ASCII (95)</option>
              <option value="multilingual" selected>Multilingual</option>
              <option value="cjk">Pan-Unicode + CJK</option>
            </select>
          </label>
          <label class="wb-chk"><input type="checkbox" id="wb-fnt-snap" checked /> Snap</label>
          <button type="button" id="wb-btn-convert" class="export-btn mini-btn export-btn-primary">${isCompiledPs2 ? 'Re-Bake .CBF' : 'Bake → .CBF'}</button>
          <button type="button" id="wb-btn-snippet" class="export-btn mini-btn icon-btn" title="Copy Crystal load snippet"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      `;
    }
    if (pipeline === 'audio') {
      return `
        <div class="wb-convert-bar">
          <label title="SPU2 RAM SFX (.VAG), optical stereo stream (.CAS), or Red Book CD-DA">Target
            <select id="wb-aud-kind" class="select-control compact-select">
              <option value="vag">SPU2 .VAG (SFX)</option>
              <option value="cas" ${/music|album|\.ogg|\.mp3|\.flac/i.test(relPath) ? 'selected' : ''}>SPU2 .CAS (Stream)</option>
              <option value="cdda">CD-DA (.RAW)</option>
            </select>
          </label>
          <label>Rate
            <select id="wb-aud-sr" class="select-control compact-select">
              <option value="16000">16 kHz</option>
              <option value="22050">22.05 kHz</option>
              <option value="24000" selected>24 kHz</option>
              <option value="44100">44.1 kHz</option>
              <option value="48000">48 kHz</option>
            </select>
          </label>
          <label class="wb-chk"><input type="checkbox" id="wb-aud-loop" /> Loop</label>
          <button type="button" id="wb-btn-convert" class="export-btn mini-btn export-btn-primary">Convert Audio</button>
          <button type="button" id="wb-btn-snippet" class="export-btn mini-btn icon-btn" title="Copy Crystal load snippet"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      `;
    }
    if (pipeline === 'video') {
      return `
        <div class="wb-convert-bar">
          <label>Res
            <select id="wb-vid-res" class="select-control compact-select">
              <option value="256x144">256×144</option>
              <option value="320x176" selected>320×176</option>
              <option value="320x240">320×240</option>
              <option value="448x256">448×256</option>
            </select>
          </label>
          <label>FPS
            <select id="wb-vid-fps" class="select-control compact-select">
              <option value="12">12</option>
              <option value="15" selected>15</option>
              <option value="24">24</option>
              <option value="30">30</option>
            </select>
          </label>
          <label>Clip
            <select id="wb-vid-dur" class="select-control compact-select">
              <option value="4" selected>4 sec</option>
              <option value="10">10 sec</option>
              <option value="0">Full</option>
            </select>
          </label>
          <button type="button" id="wb-btn-convert" class="export-btn mini-btn export-btn-primary">Transcode → CVF2</button>
          <button type="button" id="wb-btn-snippet" class="export-btn mini-btn icon-btn" title="Copy Crystal load snippet"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      `;
    }
    return '';
  }

  wireConversionButtons(relPath, pipeline, info) {
    const btnSnippet = this.detailEl.querySelector('#wb-btn-snippet');
    if (btnSnippet) {
      btnSnippet.addEventListener('click', () => {
        const code = this.snippetForPath(relPath, info.type || pipeline);
        if (this.cb.copySnippet) this.cb.copySnippet(code);
      });
    }

    const btnConvert = this.detailEl.querySelector('#wb-btn-convert');
    if (!btnConvert) return;

    btnConvert.addEventListener('click', async () => {
      btnConvert.disabled = true;
      const origLabel = btnConvert.textContent;
      btnConvert.textContent = 'Converting…';
      try {
        let kind = pipeline;
        const opts = {};
        if (pipeline === 'texture') {
          kind = 'cbt';
          opts.format = this.detailEl.querySelector('#wb-tex-fmt').value;
          opts.max_dim = parseInt(this.detailEl.querySelector('#wb-tex-dim').value, 10) || 256;
          opts.fit_mode = this.detailEl.querySelector('#wb-tex-fit').value;
          opts.nearest = this.detailEl.querySelector('#wb-tex-nearest').checked;
        } else if (pipeline === 'model') {
          kind = 'cbm';
          opts.max_texture_dim = parseInt(this.detailEl.querySelector('#wb-mdl-texdim').value, 10) || 256;
        } else if (pipeline === 'font') {
          kind = 'cbf';
          opts.point_size = parseInt(this.detailEl.querySelector('#wb-fnt-pt').value, 10) || 0;
          opts.tier = this.detailEl.querySelector('#wb-fnt-tier').value;
          opts.pixel_snap = this.detailEl.querySelector('#wb-fnt-snap').checked;
          const specEl = this.detailEl.querySelector('#wb-cbf-specimen-input');
          if (specEl && specEl.value) opts.corpus = specEl.value;
        } else if (pipeline === 'audio') {
          kind = this.detailEl.querySelector('#wb-aud-kind').value;
          opts.sample_rate = parseInt(this.detailEl.querySelector('#wb-aud-sr').value, 10) || 24000;
          opts.loop = this.detailEl.querySelector('#wb-aud-loop').checked;
        } else if (pipeline === 'video') {
          kind = 'cvf';
          const [rw, rh] = this.detailEl.querySelector('#wb-vid-res').value.split('x').map(Number);
          opts.width = rw || 320;
          opts.height = rh || 176;
          opts.fps = parseInt(this.detailEl.querySelector('#wb-vid-fps').value, 10) || 15;
          const dur = parseFloat(this.detailEl.querySelector('#wb-vid-dur').value);
          if (dur > 0) opts.duration_sec = dur;
        }
        await this.cb.convertAsset(relPath, kind, opts);
      } finally {
        if (btnConvert.isConnected) {
          btnConvert.disabled = false;
          btnConvert.textContent = origLabel;
        }
      }
    });
  }

  renderAssetInspector(relPath, info) {
    const pipeline = this.detectSourcePipeline(relPath);
    const toolbar = this.renderConversionToolbar(relPath, pipeline);

    if (info.type === 'cbt' || info.type === 'source_image') {
      this.renderTextureView(relPath, info, toolbar, pipeline);
    } else if (info.type === 'cbm') {
      this.renderModelView(relPath, info, toolbar, pipeline);
    } else if (info.type === 'cbf') {
      this.renderFontView(relPath, info, toolbar, pipeline);
    } else if (info.type === 'vag' || info.type === 'cas') {
      this.renderAudioView(relPath, info, toolbar, pipeline);
    } else if (info.type === 'cvf2' || info.type === 'cvf1') {
      this.renderVideoView(relPath, info, toolbar, pipeline);
    } else if (info.type === 'pak') {
      this.renderPakView(relPath, info);
    } else if (info.type === 'ccol') {
      this.detailEl.innerHTML = `
        <div class="wb-header-row">
          <div>
            <strong>${escHtml(relPath)}</strong>
            <span class="wb-badge">CCOL v${info.version || 1}</span>
            <span class="wb-badge">3D Collision World</span>
          </div>
          <span class="wb-meta">${formatBytes(info.file_bytes)}</span>
        </div>
        <div class="iso-kpi-grid" style="margin-top:0.45rem">
          <div class="iso-kpi-card"><span class="iso-kpi-label">Colliders</span><span class="iso-kpi-val">${info.collider_count || 0}</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">Trigger Volumes</span><span class="iso-kpi-val">${info.trigger_count || 0}</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">BVH Triangles</span><span class="iso-kpi-val">${info.triangle_count || 0}</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">EE Memory</span><span class="iso-kpi-val">${formatBytes(info.file_bytes)}</span></div>
        </div>
        <p class="wb-muted" style="margin-top:0.45rem">4-byte aligned PlayStation 2 Emotion Engine 3D collision &amp; trigger world (<code>Citrine::Collision3D::CollisionWorld3D.load("${escHtml(relPath)}")</code>).</p>
      `;
    } else if (info.type === 'cseq') {
      this.detailEl.innerHTML = `
        <div class="wb-header-row">
          <div>
            <strong>${escHtml(relPath)}</strong>
            <span class="wb-badge">CSEQ v${info.version || 1}</span>
            <span class="wb-badge">${info.loop ? 'Looping Timeline' : 'One-Shot Timeline'}</span>
          </div>
          <span class="wb-meta">${formatBytes(info.file_bytes)}</span>
        </div>
        <div class="iso-kpi-grid" style="margin-top:0.45rem">
          <div class="iso-kpi-card"><span class="iso-kpi-label">Duration</span><span class="iso-kpi-val">${info.duration_seconds || 0}s</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">Keyframe Tracks</span><span class="iso-kpi-val">${info.track_count || 0}</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">Event Cues</span><span class="iso-kpi-val">${info.cue_count || 0}</span></div>
          <div class="iso-kpi-card"><span class="iso-kpi-label">Loop</span><span class="iso-kpi-val">${info.loop ? 'Yes' : 'No'}</span></div>
        </div>
        <p class="wb-muted" style="margin-top:0.45rem">Zero-copy 4-byte aligned PlayStation 2 binary keyframe animation &amp; cue sequence.</p>
      `;
    } else if (info.type === 'media_probe') {
      this.renderMediaProbeView(relPath, info, toolbar, pipeline);
    } else {
      this.detailEl.innerHTML = `
        <div class="wb-header-row">
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">${formatBytes(info.file_bytes)}</span>
        </div>
        ${toolbar}
        <p class="wb-muted">Asset ready in workspace. Use the conversion controls above to encode for PlayStation 2.</p>
      `;
      this.wireConversionButtons(relPath, pipeline, info);
    }
  }

  drawRgbaToCanvas(canvas, rgbaBytes, w, h) {
    if (!canvas || !rgbaBytes || w <= 0 || h <= 0) return;
    canvas.width = w;
    canvas.height = h;
    const ctx = canvas.getContext('2d');
    const clamped = new Uint8ClampedArray(w * h * 4);
    clamped.set(rgbaBytes.subarray(0, Math.min(rgbaBytes.length, clamped.length)));
    ctx.putImageData(new ImageData(clamped, w, h), 0, 0);
  }

  // 1. Texture & CLUT Inspector
  renderTextureView(relPath, info, toolbar, pipeline) {
    const vramBytes = info.vram_bytes || info.width * info.height * 4;
    const vramPct = Math.min(100, (vramBytes / GS_VRAM_TOTAL) * 100).toFixed(2);
    const hasClut = Array.isArray(info.palette) && info.palette.length > 0;

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">${info.width}×${info.height}</span>
          <span class="wb-badge">${escHtml(info.format || 'RGBA')}</span>
        </div>
        <span class="wb-meta">${formatBytes(info.file_bytes)} • GS VRAM: ${formatBytes(vramBytes)} (${vramPct}%)</span>
      </div>
      ${toolbar}
      <div class="wb-meter-row" title="Graphic Synthesizer 4 MB eDRAM usage">
        <span>GS VRAM</span>
        <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, vramPct)}%"></div></div>
        <span>${info.vram_blocks_64w || Math.ceil(vramBytes / 256)} blocks</span>
      </div>
      <div class="wb-preview-grid">
        <div class="wb-canvas-card">
          <div class="wb-card-header">
            <span>Pixel Preview</span>
            <div class="wb-zoom-btns">
              <button type="button" class="export-btn mini-btn active" data-zoom="fit">Fit</button>
              <button type="button" class="export-btn mini-btn" data-zoom="1">1×</button>
              <button type="button" class="export-btn mini-btn" data-zoom="2">2×</button>
              <button type="button" class="export-btn mini-btn" data-zoom="4">4×</button>
            </div>
          </div>
          <div class="wb-checkerboard" id="wb-tex-stage">
            <canvas id="wb-tex-canvas" class="wb-pixel-canvas"></canvas>
          </div>
        </div>
        ${
          hasClut
            ? `<div class="wb-clut-card">
                <div class="wb-card-header">
                  <span>256-CLUT</span>
                  <span id="wb-clut-hover" class="wb-meta">Hover swatch</span>
                </div>
                <div id="wb-clut-grid" class="wb-clut-grid"></div>
              </div>`
            : ''
        }
      </div>
    `;

    this.wireConversionButtons(relPath, pipeline, info);
    const canvas = this.detailEl.querySelector('#wb-tex-canvas');
    this.drawRgbaToCanvas(canvas, info.rgbaBytes, info.width, info.height);

    this.detailEl.querySelectorAll('[data-zoom]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.detailEl.querySelectorAll('[data-zoom]').forEach((b) => b.classList.remove('active'));
        btn.classList.add('active');
        const z = btn.dataset.zoom;
        if (z === 'fit') {
          canvas.style.width = '';
          canvas.style.height = '';
          canvas.classList.remove('wb-zoom-fixed');
        } else {
          const factor = parseInt(z, 10) || 1;
          canvas.style.width = `${info.width * factor}px`;
          canvas.style.height = `${info.height * factor}px`;
          canvas.classList.add('wb-zoom-fixed');
        }
      });
    });

    if (hasClut) {
      const grid = this.detailEl.querySelector('#wb-clut-grid');
      const hoverLbl = this.detailEl.querySelector('#wb-clut-hover');
      const frag = document.createDocumentFragment();
      info.palette.forEach((rgba, idx) => {
        const cell = document.createElement('div');
        cell.className = 'wb-clut-cell';
        const hex =
          '#' +
          [rgba[0], rgba[1], rgba[2]]
            .map((v) => Number(v).toString(16).padStart(2, '0'))
            .join('')
            .toUpperCase();
        cell.style.backgroundColor = `rgba(${rgba[0]},${rgba[1]},${rgba[2]},${(rgba[3] / 255).toFixed(2)})`;
        cell.title = `#${idx.toString(16).padStart(2, '0').toUpperCase()} ${hex} A=${rgba[3]}`;
        cell.addEventListener('mouseenter', () => {
          hoverLbl.textContent = `#${idx.toString(16).padStart(2, '0').toUpperCase()} ${hex}`;
        });
        frag.appendChild(cell);
      });
      grid.appendChild(frag);
    }
  }

  // 2. Interactive 3D Model Orbit & Material Inspector
  renderModelView(relPath, info, toolbar, pipeline) {
    const matRows = (info.materials || [])
      .map(
        (m, i) => `
        <tr title="Material #${i}: ${escHtml(m.name)} (${m.texture_path || 'Untextured'})">
          <td>#${i}</td>
          <td class="td-truncate"><code>${escHtml(m.name)}</code></td>
          <td class="td-truncate">${m.texture_path ? `<code>${escHtml(m.texture_path)}</code>` : '<span class="wb-muted">Untextured</span>'}</td>
          <td><span class="wb-color-dot" style="background:rgb(${m.color[0]},${m.color[1]},${m.color[2]})"></span> ${m.nearest ? 'NEAR' : 'LIN'}${m.unlit ? '•UNLIT' : ''}</td>
        </tr>`
      )
      .join('');

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">${info.vertex_count} Verts • ${info.triangle_count} Tris</span>
          <span class="wb-badge">${(info.meshes || []).length} Mesh(es)</span>
        </div>
        <span class="wb-meta">${formatBytes(info.file_bytes)}</span>
      </div>
      ${toolbar}
      <div class="wb-canvas-card">
        <div class="wb-card-header">
          <span title="Drag to orbit 3D model, mouse wheel to zoom">3D Preview (Drag / Wheel)</span>
          <div class="wb-zoom-btns">
            <button type="button" class="export-btn mini-btn active" data-shade="lit">Lit</button>
            <button type="button" class="export-btn mini-btn" data-shade="wire">Wire</button>
            <button type="button" class="export-btn mini-btn" data-shade="normal">Normals</button>
            <button type="button" class="export-btn mini-btn" data-shade="uv">UV</button>
            <button type="button" class="export-btn mini-btn active" id="wb-mdl-spin">Spin</button>
          </div>
        </div>
        <div class="wb-3d-wrap">
          <canvas id="wb-3d-canvas" width="540" height="270" class="wb-3d-canvas"></canvas>
        </div>
      </div>
      <div class="wb-table-wrap">
        <table class="wb-table">
          <thead><tr><th>ID</th><th>Material</th><th>Texture</th><th>Flags</th></tr></thead>
          <tbody>${matRows || '<tr><td colspan="4">Default material</td></tr>'}</tbody>
        </table>
      </div>
    `;

    this.wireConversionButtons(relPath, pipeline, info);
    const canvas = this.detailEl.querySelector('#wb-3d-canvas');
    this.start3dOrbitRenderer(canvas, info);

    this.detailEl.querySelectorAll('[data-shade]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.detailEl.querySelectorAll('[data-shade]').forEach((b) => b.classList.remove('active'));
        btn.classList.add('active');
        this.orbitState.shadeMode = btn.dataset.shade;
      });
    });

    const spinBtn = this.detailEl.querySelector('#wb-mdl-spin');
    if (spinBtn) {
      spinBtn.addEventListener('click', () => {
        this.orbitState.autoSpin = !this.orbitState.autoSpin;
        spinBtn.classList.toggle('active', this.orbitState.autoSpin);
      });
    }
  }

  start3dOrbitRenderer(canvas, info) {
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const bmin = (info.bounds && info.bounds.min) || [-1, -1, -1];
    const bmax = (info.bounds && info.bounds.max) || [1, 1, 1];
    const cx = (bmin[0] + bmax[0]) * 0.5;
    const cy = (bmin[1] + bmax[1]) * 0.5;
    const cz = (bmin[2] + bmax[2]) * 0.5;
    const radius = Math.max(0.001, Math.hypot(bmax[0] - bmin[0], bmax[1] - bmin[1], bmax[2] - bmin[2]) * 0.5);

    this.orbitState.zoom = 1.0;

    canvas.addEventListener('pointerdown', (e) => {
      this.orbitState.dragging = true;
      this.orbitState.lastX = e.clientX;
      this.orbitState.lastY = e.clientY;
      canvas.setPointerCapture(e.pointerId);
    });
    canvas.addEventListener('pointermove', (e) => {
      if (!this.orbitState.dragging) return;
      const mx = e.clientX - this.orbitState.lastX;
      const my = e.clientY - this.orbitState.lastY;
      this.orbitState.lastX = e.clientX;
      this.orbitState.lastY = e.clientY;
      this.orbitState.yaw += mx * 0.012;
      this.orbitState.pitch = Math.max(-1.45, Math.min(1.45, this.orbitState.pitch + my * 0.012));
    });
    canvas.addEventListener('pointerup', () => {
      this.orbitState.dragging = false;
    });
    canvas.addEventListener(
      'wheel',
      (e) => {
        e.preventDefault();
        const factor = e.deltaY > 0 ? 0.9 : 1.11;
        this.orbitState.zoom = Math.max(0.25, Math.min(5.0, this.orbitState.zoom * factor));
      },
      { passive: false }
    );

    const mats = info.materials || [];
    const meshes = (info.meshes || []).filter((m) => Array.isArray(m.vertices) && Array.isArray(m.indices));

    const drawFrame = () => {
      if (!canvas.isConnected) return;
      if (this.orbitState.autoSpin && !this.orbitState.dragging) {
        this.orbitState.yaw += 0.012;
      }

      const W = canvas.width;
      const H = canvas.height;
      const styles = getComputedStyle(document.documentElement);
      const bgCol = styles.getPropertyValue('--bg-color').trim() || '#16161a';
      const fgCol = styles.getPropertyValue('--text-color').trim() || '#eaeaea';
      const dimCol = styles.getPropertyValue('--text-dim').trim() || '#777';

      ctx.fillStyle = bgCol;
      ctx.fillRect(0, 0, W, H);

      const cosY = Math.cos(this.orbitState.yaw);
      const sinY = Math.sin(this.orbitState.yaw);
      const cosP = Math.cos(this.orbitState.pitch);
      const sinP = Math.sin(this.orbitState.pitch);
      const camDist = (radius * 2.55) / this.orbitState.zoom;
      const fov = Math.min(W, H) * 0.95;

      const projectPoint = (wx, wy, wz) => {
        const x0 = wx - cx;
        const y0 = wy - cy;
        const z0 = wz - cz;
        const x1 = x0 * cosY + z0 * sinY;
        const z1 = -x0 * sinY + z0 * cosY;
        const y2 = y0 * cosP - z1 * sinP;
        const z2 = y0 * sinP + z1 * cosP + camDist;
        if (z2 <= radius * 0.05) return null;
        const inv = fov / z2;
        return [W * 0.5 + x1 * inv, H * 0.52 - y2 * inv, z2];
      };

      ctx.strokeStyle = dimCol;
      ctx.globalAlpha = 0.25;
      ctx.lineWidth = 1;
      const gridR = radius * 1.1;
      for (let g = -4; g <= 4; g++) {
        const t = (g / 4) * gridR;
        const a1 = projectPoint(cx - gridR, bmin[1], cz + t);
        const a2 = projectPoint(cx + gridR, bmin[1], cz + t);
        if (a1 && a2) {
          ctx.beginPath();
          ctx.moveTo(a1[0], a1[1]);
          ctx.lineTo(a2[0], a2[1]);
          ctx.stroke();
        }
        const b1 = projectPoint(cx + t, bmin[1], cz - gridR);
        const b2 = projectPoint(cx + t, bmin[1], cz + gridR);
        if (b1 && b2) {
          ctx.beginPath();
          ctx.moveTo(b1[0], b1[1]);
          ctx.lineTo(b2[0], b2[1]);
          ctx.stroke();
        }
      }
      ctx.globalAlpha = 1.0;

      const tris = [];
      const mode = this.orbitState.shadeMode;

      for (const ms of meshes) {
        const v = ms.vertices;
        const n = ms.normals || [];
        const uv = ms.texcoords || [];
        const idx = ms.indices;
        const mat = mats[ms.material_index] || { color: [215, 220, 228, 255] };
        const baseCol = mat.color || [215, 220, 228, 255];

        const proj = new Array(ms.vertex_count);
        for (let vi = 0; vi < ms.vertex_count; vi++) {
          proj[vi] = projectPoint(v[vi * 3], v[vi * 3 + 1], v[vi * 3 + 2]);
        }

        for (let ti = 0; ti + 2 < idx.length; ti += 3) {
          const i0 = idx[ti];
          const i1 = idx[ti + 1];
          const i2 = idx[ti + 2];
          const p0 = proj[i0];
          const p1 = proj[i1];
          const p2 = proj[i2];
          if (!p0 || !p1 || !p2) continue;

          const cross2d = (p1[0] - p0[0]) * (p2[1] - p0[1]) - (p1[1] - p0[1]) * (p2[0] - p0[0]);
          if (mode !== 'wire' && cross2d > 0) continue;

          const depth = (p0[2] + p1[2] + p2[2]) * 0.333333;
          let r = baseCol[0];
          let g = baseCol[1];
          let b = baseCol[2];

          if (mode === 'normal' || (mode === 'lit' && !mat.unlit)) {
            let nx = (n[i0 * 3] || 0) + (n[i1 * 3] || 0) + (n[i2 * 3] || 0);
            let ny = (n[i0 * 3 + 1] || 0) + (n[i1 * 3 + 1] || 0) + (n[i2 * 3 + 1] || 0);
            let nz = (n[i0 * 3 + 2] || 0) + (n[i1 * 3 + 2] || 0) + (n[i2 * 3 + 2] || 0);
            const nl = Math.hypot(nx, ny, nz) || 1;
            nx /= nl; ny /= nl; nz /= nl;
            if (mode === 'normal') {
              r = Math.round((nx * 0.5 + 0.5) * 255);
              g = Math.round((ny * 0.5 + 0.5) * 255);
              b = Math.round((nz * 0.5 + 0.5) * 255);
            } else {
              const ndotl = Math.max(0.0, nx * 0.45 + ny * 0.72 + nz * 0.52);
              const shade = 0.32 + 0.74 * ndotl;
              r = Math.min(255, Math.round(r * shade));
              g = Math.min(255, Math.round(g * shade));
              b = Math.min(255, Math.round(b * shade));
            }
          } else if (mode === 'uv') {
            const uAvg = Math.abs(((uv[i0 * 2] || 0) + (uv[i1 * 2] || 0) + (uv[i2 * 2] || 0)) / 3) % 1;
            const vAvg = Math.abs(((uv[i0 * 2 + 1] || 0) + (uv[i1 * 2 + 1] || 0) + (uv[i2 * 2 + 1] || 0)) / 3) % 1;
            r = Math.round(uAvg * 255);
            g = Math.round(vAvg * 255);
            b = 175;
          }

          tris.push({ p0, p1, p2, depth, r, g, b });
        }
      }

      tris.sort((a, b) => b.depth - a.depth);

      if (mode === 'wire') {
        ctx.strokeStyle = fgCol;
        ctx.lineWidth = 0.85;
        ctx.beginPath();
        for (const t of tris) {
          ctx.moveTo(t.p0[0], t.p0[1]);
          ctx.lineTo(t.p1[0], t.p1[1]);
          ctx.lineTo(t.p2[0], t.p2[1]);
          ctx.closePath();
        }
        ctx.stroke();
      } else {
        for (const t of tris) {
          const col = `rgb(${t.r},${t.g},${t.b})`;
          ctx.fillStyle = col;
          ctx.strokeStyle = col;
          ctx.lineWidth = 0.55;
          ctx.beginPath();
          ctx.moveTo(t.p0[0], t.p0[1]);
          ctx.lineTo(t.p1[0], t.p1[1]);
          ctx.lineTo(t.p2[0], t.p2[1]);
          ctx.closePath();
          ctx.fill();
          ctx.stroke();
        }
      }

      this.orbitAnimId = requestAnimationFrame(drawFrame);
    };

    this.orbitAnimId = requestAnimationFrame(drawFrame);
  }

  // 3. Pan-Unicode Font Atlas & Live Bitmap Specimen
  renderFontView(relPath, info, toolbar, pipeline) {
    const pageOpts = [];
    for (let p = 0; p < (info.page_count || 1); p++) {
      pageOpts.push(`<option value="${p}" ${p === info.selected_page ? 'selected' : ''}>Page ${p + 1}/${info.page_count}</option>`);
    }

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">${info.glyph_count} Glyphs</span>
          <span class="wb-badge">${info.atlas_width}×${info.atlas_height} × ${info.page_count}p</span>
        </div>
        <span class="wb-meta">Line: ${info.line_height}px • VRAM: ${formatBytes(info.vram_bytes)}</span>
      </div>
      ${toolbar}
      <div class="wb-specimen-card">
        <div class="wb-card-header">
          <span>Live Specimen</span>
          <input id="wb-cbf-specimen-input" type="text" class="wb-specimen-input" value="Hello PlayStation 2! 0123456789 ★ ♪ 冒険 風車" />
        </div>
        <div class="wb-specimen-stage">
          <canvas id="wb-cbf-specimen-canvas" width="560" height="68"></canvas>
        </div>
      </div>
      <div class="wb-canvas-card">
        <div class="wb-card-header">
          <span>PSMT8 Glyph Atlas</span>
          <div class="wb-zoom-btns">
            <select id="wb-cbf-page" class="select-control compact-select">${pageOpts.join('')}</select>
            <label class="wb-chk"><input type="checkbox" id="wb-cbf-boxes" /> Boxes</label>
          </div>
        </div>
        <div class="wb-checkerboard wb-dark-atlas">
          <canvas id="wb-cbf-atlas-canvas" class="wb-pixel-canvas"></canvas>
        </div>
      </div>
    `;

    this.wireConversionButtons(relPath, pipeline, info);
    const atlasCanvas = this.detailEl.querySelector('#wb-cbf-atlas-canvas');
    const drawAtlas = (showBoxes) => {
      this.drawRgbaToCanvas(atlasCanvas, info.rgbaBytes, info.atlas_width, info.atlas_height);
      if (showBoxes && Array.isArray(info.glyphs)) {
        const ctx = atlasCanvas.getContext('2d');
        ctx.strokeStyle = 'rgba(46, 213, 115, 0.65)';
        ctx.lineWidth = 1;
        for (const g of info.glyphs) {
          if (g[8] === info.selected_page && g[3] > 0 && g[4] > 0) {
            ctx.strokeRect(g[1] + 0.5, g[2] + 0.5, g[3], g[4]);
          }
        }
      }
    };
    drawAtlas(false);

    const boxChk = this.detailEl.querySelector('#wb-cbf-boxes');
    if (boxChk) boxChk.addEventListener('change', () => drawAtlas(boxChk.checked));

    const pgSel = this.detailEl.querySelector('#wb-cbf-page');
    if (pgSel) {
      pgSel.addEventListener('change', () => {
        this.openAsset(relPath, { pageIndex: parseInt(pgSel.value, 10) || 0 });
      });
    }

    const glyphMap = new Map();
    for (const g of info.glyphs || []) {
      glyphMap.set(g[0], g);
    }
    const specInput = this.detailEl.querySelector('#wb-cbf-specimen-input');
    const specCanvas = this.detailEl.querySelector('#wb-cbf-specimen-canvas');
    const renderSpecimen = () => {
      if (!specCanvas || !atlasCanvas) return;
      const ctx = specCanvas.getContext('2d');
      ctx.imageSmoothingEnabled = false;
      ctx.clearRect(0, 0, specCanvas.width, specCanvas.height);
      const scale = info.line_height <= 12 ? 3 : info.line_height <= 20 ? 2 : 1;
      let penX = 8;
      const penY = 8;
      const text = specInput.value || '';
      for (const ch of text) {
        const cp = ch.codePointAt(0);
        const g = glyphMap.get(cp) || glyphMap.get(63);
        if (!g) {
          penX += Math.round((info.line_height * 0.5) * scale);
          continue;
        }
        const [, sx, sy, gw, gh, xo, yo, adv, pg] = g;
        if (pg === info.selected_page && gw > 0 && gh > 0) {
          ctx.drawImage(atlasCanvas, sx, sy, gw, gh, penX + xo * scale, penY + Math.max(0, yo) * scale, gw * scale, gh * scale);
        }
        penX += Math.max(1, adv) * scale;
        if (penX > specCanvas.width - 12) break;
      }
    };
    renderSpecimen();
    if (specInput) specInput.addEventListener('input', renderSpecimen);
  }

  // 4. SPU2 ADPCM Audio Waveform & WebAudio Audition
  renderAudioView(relPath, info, toolbar, pipeline) {
    const spuBytes = info.spu2_ram_bytes || (info.type === 'cas' ? 32768 : info.file_bytes);
    const spuPct = Math.min(100, (spuBytes / SPU2_RAM_TOTAL) * 100).toFixed(2);

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">${info.type.toUpperCase()} ADPCM</span>
          <span class="wb-badge">${info.sample_rate} Hz • ${info.channels === 2 ? 'Stereo' : 'Mono'} • ${info.duration_seconds}s</span>
        </div>
        <span class="wb-meta">${formatBytes(info.file_bytes)} • SPU2: ${formatBytes(spuBytes)} (${spuPct}%)</span>
      </div>
      ${toolbar}
      <div class="wb-meter-row" title="PlayStation 2 SPU2 2 MB Sound RAM footprint">
        <span>SPU2 RAM</span>
        <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, spuPct)}%"></div></div>
        <span>${info.type === 'cas' ? '32 KB Ring Stream' : `${info.blocks} blocks`}</span>
      </div>
      <div class="wb-canvas-card">
        <div class="wb-card-header">
          <span>SPU2 4-bit ADPCM Waveform</span>
          <div class="wb-zoom-btns">
            <button type="button" id="wb-aud-play" class="export-btn mini-btn mini-btn-accent icon-btn"><i class="fa-solid fa-play"></i> Play</button>
            <button type="button" id="wb-aud-stop" class="export-btn mini-btn icon-btn"><i class="fa-solid fa-stop"></i> Stop</button>
          </div>
        </div>
        <canvas id="wb-wave-canvas" width="560" height="120" class="wb-wave-canvas"></canvas>
      </div>
    `;

    this.wireConversionButtons(relPath, pipeline, info);
    const waveCanvas = this.detailEl.querySelector('#wb-wave-canvas');
    const pcmI16 = info.pcmBytes
      ? new Int16Array(info.pcmBytes.buffer, info.pcmBytes.byteOffset, Math.floor(info.pcmBytes.byteLength / 2))
      : new Int16Array(0);
    this.drawWaveform(waveCanvas, pcmI16, info.channels || 1);

    const btnPlay = this.detailEl.querySelector('#wb-aud-play');
    const btnStop = this.detailEl.querySelector('#wb-aud-stop');
    if (btnPlay) {
      btnPlay.addEventListener('click', () => this.playDecodedPcm(pcmI16, info.sample_rate || 24000, info.channels || 1));
    }
    if (btnStop) {
      btnStop.addEventListener('click', () => this.stopAudioPlayback());
    }
  }

  drawWaveform(canvas, pcmI16, channels) {
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    const W = canvas.width;
    const H = canvas.height;
    const styles = getComputedStyle(document.documentElement);
    ctx.fillStyle = styles.getPropertyValue('--bg-color').trim() || '#141418';
    ctx.fillRect(0, 0, W, H);

    ctx.strokeStyle = styles.getPropertyValue('--border-color').trim() || '#444';
    ctx.beginPath();
    ctx.moveTo(0, H * 0.5);
    ctx.lineTo(W, H * 0.5);
    ctx.stroke();

    const frames = Math.floor(pcmI16.length / Math.max(1, channels));
    if (frames <= 0) return;

    ctx.strokeStyle = styles.getPropertyValue('--text-color').trim() || '#30e880';
    ctx.lineWidth = 1;
    ctx.beginPath();
    const step = Math.max(1, Math.floor(frames / W));
    for (let x = 0; x < W; x++) {
      const start = Math.floor((x / W) * frames);
      let minV = 32767;
      let maxV = -32768;
      for (let k = 0; k < step && start + k < frames; k++) {
        const s = pcmI16[(start + k) * channels];
        if (s < minV) minV = s;
        if (s > maxV) maxV = s;
      }
      const y1 = H * 0.5 - (maxV / 32768) * (H * 0.45);
      const y2 = H * 0.5 - (minV / 32768) * (H * 0.45);
      ctx.moveTo(x + 0.5, y1);
      ctx.lineTo(x + 0.5, Math.max(y1 + 1, y2));
    }
    ctx.stroke();
  }

  playDecodedPcm(pcmI16, sampleRate, channels) {
    this.stopAudioPlayback();
    if (!pcmI16 || pcmI16.length === 0) return;
    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    if (!AudioCtx) return;
    if (!this.audioCtx) this.audioCtx = new AudioCtx();
    if (this.audioCtx.state === 'suspended') this.audioCtx.resume();

    const ch = Math.max(1, Math.min(2, channels));
    const frameCount = Math.floor(pcmI16.length / ch);
    const audioBuf = this.audioCtx.createBuffer(ch, frameCount, sampleRate);
    for (let c = 0; c < ch; c++) {
      const dst = audioBuf.getChannelData(c);
      for (let i = 0; i < frameCount; i++) {
        dst[i] = pcmI16[i * ch + c] / 32768.0;
      }
    }
    const src = this.audioCtx.createBufferSource();
    src.buffer = audioBuf;
    src.connect(this.audioCtx.destination);
    src.start();
    this.activeAudioSource = src;
  }

  // 5. CVF2 Video Frame Scrubber & Optical Bandwidth Meter
  renderVideoView(relPath, info, toolbar, pipeline) {
    if (info.type !== 'cvf2') {
      this.detailEl.innerHTML = `
        <div class="wb-header-row"><strong>${escHtml(relPath)}</strong><span class="wb-badge">CVF1 (${formatBytes(info.file_bytes)})</span></div>
        ${toolbar}
      `;
      this.wireConversionButtons(relPath, pipeline, info);
      return;
    }

    const fps = (info.fps_num / Math.max(1, info.fps_den)).toFixed(2);
    const dvdMaxKbps = 5280 * 8;
    const bwPct = Math.min(100, (info.bitrate_kbps / dvdMaxKbps) * 100).toFixed(1);

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">CVF2 ${info.width}×${info.height} @ ${fps} fps</span>
          <span class="wb-badge">${info.frame_count} frames (${info.duration_seconds}s)</span>
        </div>
        <span class="wb-meta">${formatBytes(info.file_bytes)} • ${info.bitrate_kbps} kbps</span>
      </div>
      ${toolbar}
      <div class="wb-meter-row" title="PlayStation 2 4× DVD optical read bandwidth usage">
        <span>DVD 4× BW</span>
        <div class="wb-meter-track"><div class="wb-meter-fill" style="width:${Math.max(1, bwPct)}%"></div></div>
        <span>${(info.bitrate_kbps / 8).toFixed(0)} KB/s (${bwPct}%)</span>
      </div>
      <div class="wb-canvas-card">
        <div class="wb-card-header">
          <span>Frame #<span id="wb-cvf-fnum">${info.decoded_frame}</span> / ${Math.max(0, info.frame_count - 1)}</span>
          <input id="wb-cvf-scrub" type="range" min="0" max="${Math.max(0, info.frame_count - 1)}" value="${info.decoded_frame}" class="wb-scrub-slider" />
        </div>
        <div class="wb-checkerboard">
          <canvas id="wb-cvf-canvas" class="wb-pixel-canvas"></canvas>
        </div>
      </div>
    `;

    this.wireConversionButtons(relPath, pipeline, info);
    const canvas = this.detailEl.querySelector('#wb-cvf-canvas');
    this.drawRgbaToCanvas(canvas, info.rgbaBytes, info.width, info.height);

    const scrub = this.detailEl.querySelector('#wb-cvf-scrub');
    const fnumLbl = this.detailEl.querySelector('#wb-cvf-fnum');
    if (scrub) {
      scrub.addEventListener('input', () => {
        fnumLbl.textContent = scrub.value;
      });
      scrub.addEventListener('change', () => {
        this.openAsset(relPath, { frameIndex: parseInt(scrub.value, 10) || 0 });
      });
    }
  }

  renderPakView(relPath, info) {
    const rows = (info.entries || [])
      .map(
        (e) => `<tr title="${escHtml(e.logical_path)} • LBA +${e.offset_sector}"><td class="td-truncate"><code>${escHtml(e.logical_path)}</code></td><td>+${e.offset_sector}</td><td>${formatBytes(e.byte_size)}</td></tr>`
      )
      .join('');
    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div><strong>${escHtml(relPath)}</strong> <span class="wb-badge">CPA1 .PAK (${info.entries_count} entries)</span></div>
        <span class="wb-meta">${formatBytes(info.file_bytes)} (${info.total_sectors} sectors)</span>
      </div>
      <div class="wb-table-wrap">
        <table class="wb-table">
          <thead><tr><th>Logical VFS Path</th><th>Sector</th><th>Size</th></tr></thead>
          <tbody>${rows}</tbody>
        </table>
      </div>
    `;
  }

  renderMediaProbeView(relPath, info, toolbar, pipeline) {
    const streams = (info.probe && info.probe.streams) || [];
    const fmt = (info.probe && info.probe.format) || {};
    const streamRows = streams
      .map(
        (s) => `
        <tr>
          <td>#${s.index}</td>
          <td>${escHtml(s.codec_type)}</td>
          <td><code>${escHtml(s.codec_name)}</code></td>
          <td>${s.width ? `${s.width}×${s.height} @ ${escHtml(s.r_frame_rate || '')}` : `${s.sample_rate || ''} Hz (${s.channels || 0} ch)`}</td>
        </tr>`
      )
      .join('');

    this.detailEl.innerHTML = `
      <div class="wb-header-row">
        <div>
          <strong>${escHtml(relPath)}</strong>
          <span class="wb-badge">FFmpeg 7.1.1 Probe</span>
          ${fmt.duration ? `<span class="wb-badge">${parseFloat(fmt.duration).toFixed(2)}s</span>` : ''}
        </div>
        <span class="wb-meta">${formatBytes(info.file_bytes)}</span>
      </div>
      ${toolbar}
      <div class="wb-table-wrap">
        <table class="wb-table">
          <thead><tr><th>#</th><th>Type</th><th>Codec</th><th>Parameters</th></tr></thead>
          <tbody>${streamRows || '<tr><td colspan="4">Container probed</td></tr>'}</tbody>
        </table>
      </div>
    `;
    this.wireConversionButtons(relPath, pipeline, info);
  }
}
