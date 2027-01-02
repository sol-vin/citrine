// =============================================================================
// Citrine Web Studio — Main Browser IDE, Asset Browser & ISO Orchestrator
// =============================================================================
// Architecture:
//   - Single Clean Active Workspace (`citrine_active_workspace`) persisted in
//     IndexedDB + OPFS (with Clean Reset support in Settings)
//   - Left Pane: Pure CodeMirror 6 editor holding ONLY Crystal (.cr) & project
//     text/config files (`isCodeEditorFile`), with Focus Mode (`fa-expand`)
//   - Right Pane: 7 Categorized Tabs (each with Focus Mode):
//       1. `Files`    — Hierarchical collapsible source code tree + New/Upload
//       2. `Assets`   — All game assets browser, previewer, FFmpeg converter,
//                       CC0-1.0 library & optional example packs
//       3. `Compile`  — Compile .ELF, SPRAM/RDRAM gauges, R5900/CBC/ELF/GIFtags
//       4. `Disc&ISO` — Compact narrow-friendly LBA map, DISC.TOC & ISO export
//       5. `Docs`     — Collapsible live Game Docs + Citrine SDK Guides & API
//       6. `Load`     — 24 PS2 SDK Examples, Upload Project .ZIP & Blank Game
//       7. `Terminal` — Interactive `xterm.js` Citrine CLI & Opal TUI over PTY
//   - Real-Time Compiler & Asset Packer Logs Modal (`BroadcastChannel`)
//   - Studio Settings Modal (Palette, Font Size, Wrap, Disc Defaults, Clean Reset)
// =============================================================================

import {
  EditorView,
  EditorState,
  Compartment,
  keymap,
  lineNumbers,
  highlightActiveLineGutter,
  highlightSpecialChars,
  drawSelection,
  dropCursor,
  rectangularSelection,
  crosshairCursor,
  highlightActiveLine,
  defaultKeymap,
  history,
  historyKeymap,
  indentWithTab,
  indentOnInput,
  syntaxHighlighting,
  HighlightStyle,
  bracketMatching,
  foldGutter,
  foldKeymap,
  StreamLanguage,
  tags,
  crystal,
  yaml,
  setDiagnostics,
  lintGutter,
  closeBrackets,
  closeBracketsKeymap,
  autocompletion,
  completionKeymap,
  searchKeymap,
  highlightSelectionMatches,
} from '../vendor/codemirror.bundle.js';

import { Terminal, FitAddon, WebLinksAddon } from '../vendor/xterm.bundle.js';
import { CITRINE_EXAMPLES, CITRINE_CC0_LIBRARY } from './examples_catalog.generated.js';
import {
  isTextPath,
  isCodeEditorFile,
  isGameAssetPath,
  formatBytes,
  loadProjectRecord,
  saveProjectRecord,
  deleteProjectRecord,
  cleanResetAllBrowserStorage,
  writeBinaryAsset,
  readBinaryAsset,
  deleteBinaryAsset,
  fetchLazyBinaryBytes,
  hydrateLazyBinaryAssets,
  getOpfsBuildIsoFile,
  appendCc0Attribution,
  extractZipArchive,
  createProjectZipBlob,
  triggerDownloadFileOrBlob,
} from './storage.js';
import {
  pullGitHubRepository,
  getSavedGitHubToken,
  saveGitHubToken,
} from './github_loader.js';
import { AssetWorkbenchController } from './workbench.js';
import { IsoStudioController } from './iso_studio.js';
import { HardwareInspectorController } from './inspector.js';
import { DocsViewerController } from './docs_viewer.js';
import { EmulatorStudioController } from './emulator_studio.js';
import {
  citrineCrystalLang,
  getLanguageExtensionForPath,
  studioHighlightStyle,
  syncSyntaxPalette,
  getActiveSyntaxScheme,
} from './syntax_highlight.js';

const WORKSPACE_ID = 'citrine_active_workspace';
const LEGACY_ACTIVE_KEY = 'citrine_active_project_id_v1';
const SETTINGS_STORAGE_KEY = 'citrine_studio_settings_v1';

const DEFAULT_SETTINGS = {
  fontSize: 13,
  syntaxMode: 'auto',
  wordWrap: false,
  releaseMode: false,
  defaultMedia: 'auto',
  packPak: true,
  autoOpenLogs: false,
};

const RIGHT_PANEL_META = {
  files: { icon: 'fa-solid fa-folder-tree', title: 'FILES // Source Tree' },
  assets: { icon: 'fa-solid fa-cubes', title: 'ASSETS // Game Media & Converters' },
  compile: { icon: 'fa-solid fa-microchip', title: 'COMPILE // BOOT.ELF & R5900 Inspector' },
  iso: { icon: 'fa-solid fa-compact-disc', title: 'DISC & ISO // Optical Layout' },
  play: { icon: 'fa-solid fa-tv', title: 'PLAY // PlayStation 2 Emulator (TabStationToo)' },
  docs: { icon: 'fa-solid fa-book', title: 'DOCS // Game & Citrine SDK' },
  load: { icon: 'fa-solid fa-folder-open', title: 'LOAD // Examples, GitHub & .ZIP' },
  terminal: { icon: 'fa-solid fa-terminal', title: 'TERMINAL // Citrine CLI & Opal TUI' },
};

// SharedArrayBuffer PTY indices (matches `citrine_studio.worker.js`)
const PTY_SEQ = 0;
const PTY_WRITE_HEAD = 1;
const PTY_READ_TAIL = 2;
const PTY_RAW_MODE = 3;
const PTY_ECHO_MODE = 4;
const PTY_COLS = 5;
const PTY_ROWS = 6;
const PTY_EOF_FLAG = 7;
const PTY_INTR_FLAG = 8;
const PTY_RING_OFFSET = 64;
const PTY_RING_SIZE = 65536;
const PTY_RING_MASK = 65535;

function loadSavedSettings() {
  try {
    const raw = localStorage.getItem(SETTINGS_STORAGE_KEY);
    if (raw) {
      const parsed = JSON.parse(raw);
      return Object.assign({}, DEFAULT_SETTINGS, parsed);
    }
  } catch (_) {}
  return Object.assign({}, DEFAULT_SETTINGS);
}

const state = {
  wasmReady: false,
  uiBooted: false,
  studioReady: false,
  busy: false,
  settings: loadSavedSettings(),
  project: null, // { id: WORKSPACE_ID, name, entry, exampleId, mountedExtras, discConfig, textFiles, binaryFiles }
  openTabs: [],
  activeFile: 'main.cr',
  activeRightPanel: 'files',
  focusMode: 'none', // 'none' | 'editor' | 'right'
  collapsedFolders: new Set(),
  filesInlinePrompt: null, // null | { mode: 'new-file' | 'new-folder' | 'rename', targetPath?: string, defaultVal: string }
  cBridgeScaffoldOpen: false,
  cBridgeScaffoldKind: 'cpp', // 'c' | 'cpp'
  loadNewBlankOpen: false,
  lastIsoResult: null,
  examplesCategory: 'basic',
  examplesTier: 'ALL',
  examplesQuery: '',
  cc0Category: 'ALL',
  cc0Query: '',
  cliRunning: false,
  buildActive: false,
  buildStartTime: 0,
  buildElapsedTimer: 0,
  buildStage: 'Initializing WebAssembly',
  buildStatusLabel: 'Booting…',
  buildLogs: [],
  autoOpenedThisBuild: false,
  cleanResetArmed: false,
  cleanResetTimer: 0,
};

// DOM References
const el = {
  activeProjectPill: document.getElementById('active-project-pill'),
  projectTitleBanner: document.getElementById('project-title-banner'),
  btnPlayPs2: document.getElementById('btn-play-ps2'),
  btnBuildIso: document.getElementById('btn-build-iso'),
  btnExportZip: document.getElementById('btn-export-zip'),
  btnSaveLocal: document.getElementById('btn-save-local'),
  btnSaveLocalLabel: document.getElementById('btn-save-local-label'),

  btnCompilerLog: document.getElementById('btn-compiler-log'),
  statusIcon: document.getElementById('status-icon'),
  statusText: document.getElementById('status-text'),
  compilerLogBadge: document.getElementById('compiler-log-badge'),
  btnSettings: document.getElementById('btn-settings'),

  workspaceSplit: document.getElementById('workspace-split'),
  editorWindow: document.getElementById('editor-window'),
  outputWindow: document.getElementById('output-window'),
  splitGutter: document.getElementById('split-gutter'),

  activeFileBanner: document.getElementById('active-file-banner'),
  btnFormat: document.getElementById('btn-format'),
  btnFocusEditor: document.getElementById('btn-focus-editor'),
  fileTabs: document.getElementById('file-tabs'),
  editorMount: document.getElementById('editor-mount'),
  cursorPos: document.getElementById('cursor-pos'),
  entryIndicator: document.getElementById('entry-indicator'),

  rightPaneHeading: document.getElementById('right-pane-heading'),
  btnFocusOutput: document.getElementById('btn-focus-output'),
  panelTabs: document.getElementById('studio-panel-tabs'),
  progressStrip: document.getElementById('progress-strip'),
  progressStage: document.getElementById('progress-stage-label'),
  progressDetail: document.getElementById('progress-detail-label'),
  progressFill: document.getElementById('progress-bar-fill'),

  panelFiles: document.getElementById('panel-files'),
  panelAssets: document.getElementById('panel-assets'),
  panelCompile: document.getElementById('panel-compile'),
  panelIso: document.getElementById('panel-iso'),
  panelPlay: document.getElementById('panel-play'),
  panelDocs: document.getElementById('panel-docs'),
  panelLoad: document.getElementById('panel-load'),
  panelTerminal: document.getElementById('panel-terminal'),

  termHost: document.getElementById('terminal-output'),
  ptyForm: document.getElementById('pty-cmd-form'),
  ptyInput: document.getElementById('pty-cmd-input'),
  btnClearTerm: document.getElementById('btn-clear-term'),

  inpUploadSource: document.getElementById('inp-upload-source'),
  inpUploadAssets: document.getElementById('inp-upload-assets'),
  inpUploadZip: document.getElementById('inp-upload-zip'),

  compilerLogModal: document.getElementById('compiler-log-modal-overlay'),
  compilerLogClose: document.getElementById('compiler-log-modal-close'),
  btnCopyCompilerLog: document.getElementById('btn-copy-compiler-log'),
  btnClearCompilerLog: document.getElementById('btn-clear-compiler-log'),
  logModalStatus: document.getElementById('log-modal-status'),
  logModalStage: document.getElementById('log-modal-stage'),
  logModalElapsed: document.getElementById('log-modal-elapsed'),
  versionLabel: document.getElementById('studio-version-label'),
  compilerLogPre: document.getElementById('compiler-log-pre'),

  settingsModal: document.getElementById('settings-modal-overlay'),
  settingsClose: document.getElementById('settings-modal-close'),
  btnPaletteCatalog: document.getElementById('btn-palette-catalog'),
  setFontSize: document.getElementById('set-font-size'),
  setSyntaxMode: document.getElementById('set-syntax-mode'),
  setWordWrap: document.getElementById('set-word-wrap'),
  setReleaseMode: document.getElementById('set-release-mode'),
  setDefaultMedia: document.getElementById('set-default-media'),
  setPackPak: document.getElementById('set-pack-pak'),
  setAutoLogModal: document.getElementById('set-auto-log-modal'),
  btnCleanReset: document.getElementById('btn-clean-reset'),
  btnCleanResetLabel: document.getElementById('btn-clean-reset-label'),

  cc0Modal: document.getElementById('cc0-modal-overlay'),
  cc0Close: document.getElementById('cc0-modal-close'),
  cc0CatBar: document.getElementById('cc0-cat-bar'),
  cc0Search: document.getElementById('cc0-search-input'),
  cc0Grid: document.getElementById('cc0-catalog-grid'),

  examplesModal: document.getElementById('examples-modal-overlay'),
  examplesClose: document.getElementById('examples-modal-close'),
  examplesTabBasic: document.getElementById('examples-tab-basic'),
  examplesTabAdvanced: document.getElementById('examples-tab-advanced'),
  examplesCntBasic: document.getElementById('examples-cnt-basic'),
  examplesCntAdvanced: document.getElementById('examples-cnt-advanced'),
  examplesSearch: document.getElementById('examples-search-input'),
  examplesResultSummary: document.getElementById('examples-result-summary'),
  examplesGroupBar: document.getElementById('examples-group-bar'),
  examplesContent: document.getElementById('examples-modal-content'),
};

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

// -----------------------------------------------------------------------------
// 1. Live Compiler & Asset Packer Logs Engine (`BroadcastChannel`)
// -----------------------------------------------------------------------------
function setStatusBadge(kind, text) {
  if (el.btnCompilerLog) {
    el.btnCompilerLog.className = `export-btn compiler-status-btn status-${kind}`;
  }
  if (el.statusText) {
    el.statusText.textContent = text;
  }
  if (el.statusIcon) {
    if (kind === 'booting' || kind === 'running') {
      el.statusIcon.className = 'fa-solid fa-circle-notch fa-spin';
    } else if (kind === 'error') {
      el.statusIcon.className = 'fa-solid fa-triangle-exclamation';
    } else {
      el.statusIcon.className = 'fa-solid fa-circle-check';
    }
  }
}

function appendCompilerLogLine(level, text, stage = '') {
  const clean = String(text || '').replace(/\r/g, '').trimEnd();
  if (stage) {
    state.buildStage = stage;
    if (el.logModalStage) el.logModalStage.textContent = stage;
  }
  if (!clean) return;

  const prefix = state.buildActive
    ? `[+${((performance.now() - state.buildStartTime) / 1000).toFixed(2)}s]`
    : `[${new Date().toLocaleTimeString([], { hour12: false })}]`;

  const lines = clean.split('\n');
  const recentWindow = state.buildLogs.slice(-16).map((s) => s.replace(/^\[[^\]]+\]\s*/, ''));
  for (const ln of lines) {
    const trimmedLn = ln.trim();
    if (!trimmedLn) continue;
    // Skip duplicate echo when `citrine_studio_wasm` reprints a macro-tool STDERR line already streamed live
    if (recentWindow.includes(trimmedLn)) continue;
    recentWindow.push(trimmedLn);
    state.buildLogs.push(`${prefix} ${ln}`);
    if (state.buildActive && (/^\[pack_|^Compiling|^Linking|^Encoding|^Mastering|^Running asset packer/i.test(trimmedLn) || level === 'stage')) {
      state.buildStage = trimmedLn.slice(0, 90);
      if (el.logModalStage) el.logModalStage.textContent = state.buildStage;
      if (el.statusText) el.statusText.textContent = state.buildStage;
    }
  }
  if (state.buildLogs.length > 600) {
    state.buildLogs = state.buildLogs.slice(-600);
  }
  renderCompilerLogModalContents();
}

function renderCompilerLogModalContents() {
  if (el.compilerLogBadge) {
    el.compilerLogBadge.textContent = state.buildLogs.length > 0 ? `Logs (${state.buildLogs.length})` : 'Logs';
  }
  if (el.logModalStatus) {
    el.logModalStatus.textContent = state.buildStatusLabel;
  }
  if (el.logModalStage) {
    el.logModalStage.textContent = state.buildStage;
  }
  if (el.compilerLogPre) {
    el.compilerLogPre.textContent =
      state.buildLogs.length > 0
        ? state.buildLogs.join('\n')
        : 'No compiler or asset packer logs recorded yet. Run Compile .ELF or Build .ISO to view real-time toolchain output.';
    el.compilerLogPre.scrollTop = el.compilerLogPre.scrollHeight;
  }
}

function startBuildOperation(title) {
  clearInterval(state.buildElapsedTimer);
  state.buildActive = true;
  state.buildStartTime = performance.now();
  state.buildStatusLabel = 'Running…';
  state.buildStage = title;
  state.autoOpenedThisBuild = false;
  if (el.logModalElapsed) el.logModalElapsed.textContent = '0.0s';
  appendCompilerLogLine('stage', `── ${title} ──`, title);

  state.buildElapsedTimer = setInterval(() => {
    if (!state.buildActive) return;
    const elapsedMs = performance.now() - state.buildStartTime;
    if (el.logModalElapsed) {
      el.logModalElapsed.textContent = `${(elapsedMs / 1000).toFixed(1)}s`;
    }
    if (state.settings.autoOpenLogs && elapsedMs > 2500 && !state.autoOpenedThisBuild) {
      state.autoOpenedThisBuild = true;
      openCompilerLogModal();
    }
  }, 150);
}

function finishBuildOperation(ok, summary) {
  clearInterval(state.buildElapsedTimer);
  const elapsedSec = state.buildStartTime > 0 ? ((performance.now() - state.buildStartTime) / 1000).toFixed(2) : '0.00';
  state.buildActive = false;
  state.buildStatusLabel = ok ? 'Succeeded' : 'Failed';
  state.buildStage = summary;
  if (el.logModalElapsed) el.logModalElapsed.textContent = `${elapsedSec}s`;
  appendCompilerLogLine(ok ? 'info' : 'error', `${ok ? '✓' : '✗'} ${summary} (${elapsedSec}s)`, summary);
}

function openCompilerLogModal() {
  renderCompilerLogModalContents();
  el.compilerLogModal.classList.remove('hidden');
}

const hasBroadcastChannel = typeof BroadcastChannel !== 'undefined';
if (hasBroadcastChannel) {
  const logChan = new BroadcastChannel('citrine_build_logs_v1');
  logChan.onmessage = (ev) => {
    const msg = ev.data || {};
    if (msg.type === 'build-log') {
      appendCompilerLogLine(msg.level || 'info', msg.text || '', msg.stage || '');
    }
  };
}

function showProgress(text, pct = 50, detail = 'WebAssembly') {
  el.progressStrip.classList.remove('hidden');
  el.progressStage.textContent = text;
  el.progressDetail.textContent = detail;
  el.progressFill.style.width = `${Math.max(4, Math.min(100, pct))}%`;
}

function hideProgress() {
  el.progressStrip.classList.add('hidden');
}

// -----------------------------------------------------------------------------
// 2. Focus Modes (`none` | `editor` | `right`) with FontAwesome Icons
// -----------------------------------------------------------------------------
function getRightFocusIconClass() {
  return state.focusMode === 'right' ? 'fa-solid fa-compress' : 'fa-solid fa-expand';
}

function syncFocusIcons() {
  const editorFocused = state.focusMode === 'editor';
  const rightFocused = state.focusMode === 'right';

  if (el.btnFocusEditor) {
    el.btnFocusEditor.classList.toggle('active', editorFocused);
    const ic = el.btnFocusEditor.querySelector('i');
    if (ic) ic.className = editorFocused ? 'fa-solid fa-compress' : 'fa-solid fa-expand';
  }

  if (el.btnFocusOutput) {
    el.btnFocusOutput.classList.toggle('active', rightFocused);
    const ic = el.btnFocusOutput.querySelector('i');
    if (ic) ic.className = rightFocused ? 'fa-solid fa-compress' : 'fa-solid fa-expand';
  }

  if (el.outputWindow) {
    el.outputWindow.querySelectorAll('[data-focus-tab]').forEach((btn) => {
      btn.classList.toggle('active', rightFocused);
      const ic = btn.querySelector('i');
      if (ic) ic.className = rightFocused ? 'fa-solid fa-compress' : 'fa-solid fa-expand';
    });
  }
}

function setFocusMode(nextMode) {
  const mode = nextMode === 'editor' || nextMode === 'right' ? nextMode : 'none';
  state.focusMode = mode;
  el.workspaceSplit.classList.toggle('focus-editor', mode === 'editor');
  el.workspaceSplit.classList.toggle('focus-right', mode === 'right');
  syncFocusIcons();
  if (state.activeRightPanel === 'terminal') {
    setTimeout(() => {
      try { fitAddon.fit(); } catch (_) {}
    }, 25);
  }
}

// -----------------------------------------------------------------------------
// 3. CodeMirror 6 Editor Initialization (Crystal & Text Files ONLY)
// -----------------------------------------------------------------------------
const langCompartment = new Compartment();
const fontSizeCompartment = new Compartment();
const wrapCompartment = new Compartment();

function refreshEditorSyntaxPalette(explicitPalette = null, explicitColors = null) {
  const pe = window.PaletteEngine;
  const pal = explicitPalette || (pe && pe.currentPalette) || (window.SITE_PALETTES && window.SITE_PALETTES[0]) || null;
  const cols =
    explicitColors ||
    (pe && pal && typeof pe.getResolvedColors === 'function' ? pe.getResolvedColors(pal) : (pal && pal.colors) || {});
  return syncSyntaxPalette(pal, cols, state.settings.syntaxMode || 'auto');
}

refreshEditorSyntaxPalette();

function makeFontSizeExtension(px) {
  const size = Math.max(10, Math.min(22, Number(px) || 13));
  return EditorView.theme({
    '&': { fontSize: `${size}px` },
    '.cm-content, .cm-gutters': { fontSize: `${size}px` },
  });
}

let suppressEditorSave = false;
let autosaveTimer = 0;
let docsRefreshTimer = 0;

const editorView = new EditorView({
  state: EditorState.create({
    doc: '',
    extensions: [
      lineNumbers(),
      highlightActiveLineGutter(),
      highlightSpecialChars(),
      history(),
      foldGutter(),
      drawSelection(),
      dropCursor(),
      EditorState.allowMultipleSelections.of(true),
      indentOnInput(),
      syntaxHighlighting(studioHighlightStyle, { fallback: true }),
      bracketMatching(),
      closeBrackets(),
      autocompletion(),
      rectangularSelection(),
      crosshairCursor(),
      highlightActiveLine(),
      highlightSelectionMatches(),
      lintGutter(),
      langCompartment.of(citrineCrystalLang),
      fontSizeCompartment.of(makeFontSizeExtension(state.settings.fontSize)),
      wrapCompartment.of(state.settings.wordWrap ? EditorView.lineWrapping : []),
      keymap.of([
        {
          key: 'Mod-Enter',
          run: () => {
            compileCurrentWorkspace();
            return true;
          },
        },
        {
          key: 'Mod-Shift-r',
          run: () => {
            buildAndPlayIso();
            return true;
          },
        },
        {
          key: 'Mod-Shift-b',
          run: () => {
            buildAndDownloadIso(true);
            return true;
          },
        },
        {
          key: 'Mod-Shift-f',
          run: () => {
            formatCurrentEditorFile();
            return true;
          },
        },
        indentWithTab,
        ...closeBracketsKeymap,
        ...defaultKeymap,
        ...searchKeymap,
        ...historyKeymap,
        ...foldKeymap,
        ...completionKeymap,
      ]),
      EditorView.updateListener.of((update) => {
        if (update.selectionSet || update.docChanged) {
          const pos = update.state.selection.main.head;
          const line = update.state.doc.lineAt(pos);
          el.cursorPos.textContent = `Ln ${line.number}, Col ${pos - line.from + 1}`;
        }
        if (update.docChanged && !suppressEditorSave && state.project && isCodeEditorFile(state.activeFile)) {
          state.project.textFiles[state.activeFile] = update.state.doc.toString();
          scheduleAutosave();
          if (state.activeRightPanel === 'docs' && state.studioReady) {
            clearTimeout(docsRefreshTimer);
            docsRefreshTimer = setTimeout(() => {
              docsCtrl.refreshGameDocs(true);
            }, 420);
          }
        }
      }),
    ],
  }),
  parent: el.editorMount,
});

function getSourceFileIconClass(relPath) {
  const lower = String(relPath || '').toLowerCase();
  if (lower.endsWith('.cr')) return 'fa-regular fa-gem';
  if (lower.endsWith('.c')) return 'fa-solid fa-c';
  if (/\.(?:cc|cpp|cxx)$/.test(lower)) return 'fa-solid fa-code';
  if (/\.(?:h|hh|hpp|hxx|inl)$/.test(lower)) return 'fa-solid fa-heading';
  return 'fa-regular fa-file-lines';
}

function setEditorDocument(relPath, content) {
  suppressEditorSave = true;
  editorView.dispatch({
    changes: { from: 0, to: editorView.state.doc.length, insert: content || '' },
    effects: langCompartment.reconfigure(getLanguageExtensionForPath(relPath)),
  });
  editorView.dispatch(setDiagnostics(editorView.state, []));
  if (el.activeFileBanner) el.activeFileBanner.textContent = relPath;
  if (el.btnFormat) {
    const isCr = String(relPath || '').toLowerCase().endsWith('.cr');
    el.btnFormat.disabled = !isCr;
    el.btnFormat.title = isCr
      ? 'Format current Crystal file (Ctrl+Shift+F)'
      : 'Code formatter is available for Crystal (.cr) files';
  }
  suppressEditorSave = false;
}

function resolveDiagnosticProjectFile(rawFile) {
  if (!rawFile || !state.project || !state.project.textFiles) return null;
  let clean = String(rawFile).replace(/\\/g, '/').trim();
  if (!clean) return null;
  clean = clean.replace(/^\/work\/project\//, '').replace(/^\.\//, '').replace(/^\/+/, '');
  if (state.project.textFiles[clean] !== undefined && isCodeEditorFile(clean)) {
    return clean;
  }
  const allCode = listSourceCodeFiles();
  const suffixHit = allCode.find((k) => clean.endsWith(`/${k}`) || k.endsWith(`/${clean}`));
  return suffixHit || null;
}

async function applyCompileDiagnostic(errObj) {
  if (!errObj || !errObj.line) {
    editorView.dispatch(setDiagnostics(editorView.state, []));
    return;
  }
  const diagFile = resolveDiagnosticProjectFile(errObj.file);
  if (diagFile && diagFile !== state.activeFile) {
    if (state.focusMode === 'right') setFocusMode('none');
    await openFileInStudio(diagFile);
  }
  const lineNum = Math.max(1, Math.min(editorView.state.doc.lines, Number(errObj.line) || 1));
  const lineInfo = editorView.state.doc.line(lineNum);
  const colOff = Math.max(0, Math.min(lineInfo.length, (Number(errObj.column) || 1) - 1));
  const from = lineInfo.from + colOff;
  const to = Math.min(lineInfo.to, from + Math.max(1, Number(errObj.size) || lineInfo.length - colOff || 1));
  editorView.dispatch({
    selection: { anchor: from, head: from },
    effects: EditorView.scrollIntoView(from, { y: 'center' }),
  });
  editorView.dispatch(
    setDiagnostics(editorView.state, [
      {
        from,
        to: Math.max(from, to),
        severity: 'error',
        message: errObj.error || errObj.message || 'Compile error',
      },
    ])
  );
}

// -----------------------------------------------------------------------------
// 4. Interactive `xterm.js` Terminal & Virtual PTY (`SharedArrayBuffer`)
// -----------------------------------------------------------------------------
function buildXtermTheme(colors = {}) {
  const bg = colors.bgWindow || colors.bgColor || '#faf6ee';
  const fg = colors.textColor || '#1c1c1e';
  const acc = colors.accentColor || fg;
  return {
    background: bg,
    foreground: fg,
    cursor: acc,
    cursorAccent: bg,
    selectionBackground: fg + '33',
  };
}

const xterm = new Terminal({
  cursorBlink: true,
  convertEol: true,
  fontFamily: "'JetBrains Mono', 'Cascadia Code', Consolas, monospace",
  fontSize: 12.5,
  scrollback: 5000,
  theme: buildXtermTheme(),
});
const fitAddon = new FitAddon();
xterm.loadAddon(fitAddon);
xterm.loadAddon(new WebLinksAddon());
xterm.open(el.termHost);

const ptySab =
  typeof SharedArrayBuffer !== 'undefined' ? new SharedArrayBuffer(PTY_RING_OFFSET + PTY_RING_SIZE) : null;
const ptyCtrl = ptySab ? new Int32Array(ptySab, 0, 16) : null;
const ptyRing = ptySab ? new Uint8Array(ptySab, PTY_RING_OFFSET, PTY_RING_SIZE) : null;

function pushPtyInput(str) {
  if (!ptyCtrl || !ptyRing) return;
  const bytes = new TextEncoder().encode(str);
  let head = Atomics.load(ptyCtrl, PTY_WRITE_HEAD);
  for (let i = 0; i < bytes.length; i++) {
    ptyRing[head & PTY_RING_MASK] = bytes[i];
    head++;
  }
  Atomics.store(ptyCtrl, PTY_WRITE_HEAD, head);
  Atomics.add(ptyCtrl, PTY_SEQ, 1);
  Atomics.notify(ptyCtrl, PTY_SEQ, 1);
}

xterm.onData((data) => {
  if (state.cliRunning) {
    pushPtyInput(data);
  }
});

xterm.writeln('\x1b[1m[CITRINE PS2 WEB STUDIO // INTERACTIVE VIRTUAL PTY]\x1b[0m');
xterm.writeln('Run Citrine CLI commands or launch the full-screen \x1b[1mcitrine ui\x1b[0m Opal TUI.\r\n');

// -----------------------------------------------------------------------------
// 5. Dedicated Studio Worker & Top-Level Sibling Macro-Tool Worker RPC Client
// -----------------------------------------------------------------------------
const studioWorker = new Worker(new URL('./citrine_studio.worker.js?v=20261230c', import.meta.url), { type: 'module' });
let macroToolWorker = null;
let nextReqId = 1;
const pendingRpc = new Map();

function ensureTopLevelMacroToolWorker() {
  if (!macroToolWorker) {
    macroToolWorker = new Worker(new URL('./citrine_tool_compiler.worker.js?v=20261230c', import.meta.url), {
      type: 'module',
    });
    macroToolWorker.onmessage = (ev) => {
      const tmsg = ev.data || {};
      if (tmsg.type === 'tool-status' && (state.busy || state.cliRunning)) {
        setStatusBadge('running', tmsg.text);
        showProgress(tmsg.text, 68, 'Asset Packer');
      }
    };
    macroToolWorker.onerror = (err) => {
      const errText = err && err.message ? err.message : 'Macro-tool worker error';
      appendCompilerLogLine('error', `Macro-tool worker error: ${errText}`);
    };
  }
  return macroToolWorker;
}

function callWorker(cmd, payload = {}, transfers = []) {
  return new Promise((resolve, reject) => {
    const requestId = nextReqId++;
    pendingRpc.set(requestId, { resolve, reject });
    studioWorker.postMessage(Object.assign({ cmd, requestId }, payload), transfers);
  });
}

studioWorker.onmessage = async (ev) => {
  const msg = ev.data || {};
  if (msg.type === 'build-log') {
    if (!hasBroadcastChannel) {
      appendCompilerLogLine(msg.level || 'info', msg.text || '', msg.stage || '');
    }
    return;
  }
  if (msg.type === 'boot-status') {
    state.buildStatusLabel = 'Booting…';
    state.buildStage = msg.text;
    setStatusBadge('booting', msg.text);
    showProgress(msg.text, msg.percent || 50, 'Boot');
    renderCompilerLogModalContents();
    return;
  }
  if (msg.type === 'boot-error') {
    state.buildStatusLabel = 'Boot Failed';
    setStatusBadge('error', 'WASM Boot Failed');
    hideProgress();
    appendCompilerLogLine('error', `WASM Boot Error: ${msg.error}`);
    xterm.writeln(`\r\n\x1b[31m[Boot Error] ${msg.error}\x1b[0m`);
    return;
  }
  if (msg.type === 'ready') {
    state.wasmReady = true;
    state.studioReady = Boolean(state.wasmReady && state.uiBooted && state.project && !window.__citrineResetting);
    state.buildStatusLabel = 'Ready';
    state.buildStage = 'Idle (Toolchain Ready)';
    hideProgress();
    const v = msg.version || {};
    if (el.versionLabel) {
      el.versionLabel.textContent = `Citrine v${v.citrine_version || '0.3'} • Crystal ${v.crystal_version || '1.23'} • ${v.media_version || 'FFmpeg 7.1.1'}`;
    }
    const readyText = msg.fromCache ? 'Studio Ready (Cached)' : 'Studio Ready';
    setStatusBadge('ready', readyText);
    appendCompilerLogLine('info', `Citrine v${v.citrine_version || '0.3'} (${v.media_version || 'FFmpeg 7.1.1'}) ready.`);
    xterm.writeln(`[Ready] Citrine v${v.citrine_version} (${v.media_version}) initialized.\r\n`);
    if (state.project) {
      docsCtrl.refreshGameDocs(false);
    }
    return;
  }
  if (msg.type === 'invoke-macro-tool' || msg.type === 'invoke-c-compiler') {
    const workerCmd = msg.type === 'invoke-c-compiler' ? 'compile-c-mips' : 'invoke-macro-tool';
    try {
      const tw = ensureTopLevelMacroToolWorker();
      tw.postMessage({
        cmd: workerCmd,
        baseUrl: msg.baseUrl,
        reqJson: msg.reqJson,
        filesSnapshot: msg.filesSnapshot,
        latchSab: msg.latchSab,
        xferSab: msg.xferSab,
      });
    } catch (err) {
      // Unblock studioWorker immediately if worker creation fails
      if (msg.latchSab && msg.xferSab) {
        const latch = new Int32Array(msg.latchSab);
        const xfer = new Uint8Array(msg.xferSab);
        const eb = new TextEncoder().encode(err && err.message ? err.message : String(err));
        const n = Math.min(eb.byteLength, xfer.byteLength);
        xfer.set(eb.subarray(0, n), 0);
        Atomics.store(latch, 1, n);
        Atomics.store(latch, 0, -1);
        Atomics.notify(latch, 0, 1);
      }
    }
    return;
  }
  if (msg.type === 'status') {
    if (state.busy || state.cliRunning) {
      setStatusBadge('running', msg.text);
      showProgress(msg.text, 65, 'Toolchain');
    }
    return;
  }
  if (msg.type === 'tool-emitted-files' && state.project && Array.isArray(msg.files)) {
    for (const f of msg.files) {
      if (f.path.startsWith('.citrine/cache/tool_manifest') || f.path.startsWith('.citrine/cache/sessions/')) continue;
      await writeBinaryAsset(state.project.id, f.path, f.bytes);
      state.project.binaryFiles[f.path] = { size: f.size };
    }
    await saveProjectRecord(state.project);
    assetsCtrl.refreshAssetList(false);
    return;
  }
  if (msg.type === 'pty-stdout' || msg.type === 'pty-stderr') {
    xterm.write(msg.text);
    return;
  }
  if (msg.type === 'cli-exit') {
    state.cliRunning = false;
    setStatusBadge('ready', `CLI exited (${msg.exitCode})`);
    if (msg.workspaceSnapshot && state.project) {
      await ingestWorkerSnapshotChanges(msg.workspaceSnapshot);
    }
    const waiter = pendingRpc.get(msg.requestId);
    if (waiter) {
      pendingRpc.delete(msg.requestId);
      waiter.resolve(msg);
    }
    return;
  }
  if (msg.type === 'rpc-result') {
    const waiter = pendingRpc.get(msg.requestId);
    if (waiter) {
      pendingRpc.delete(msg.requestId);
      waiter.resolve(msg.result);
    }
  }
};

studioWorker.postMessage({ cmd: 'init' });

// -----------------------------------------------------------------------------
// 6. Categorized Right-Pane Navigation & Controllers (7 Tabs)
// -----------------------------------------------------------------------------
function switchRightPanel(panelName) {
  const normalized = panelName === 'workbench' ? 'assets' : panelName === 'inspector' ? 'compile' : panelName;
  if (!RIGHT_PANEL_META[normalized]) return;
  state.activeRightPanel = normalized;

  const meta = RIGHT_PANEL_META[normalized];
  if (el.rightPaneHeading) {
    el.rightPaneHeading.innerHTML = `<i class="${meta.icon}"></i><span>${escHtml(meta.title)}</span>`;
  }

  el.panelTabs.querySelectorAll('.panel-tab').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.panel === normalized);
  });

  el.panelFiles.classList.toggle('hidden', normalized !== 'files');
  el.panelAssets.classList.toggle('hidden', normalized !== 'assets');
  el.panelCompile.classList.toggle('hidden', normalized !== 'compile');
  el.panelIso.classList.toggle('hidden', normalized !== 'iso');
  if (el.panelPlay) el.panelPlay.classList.toggle('hidden', normalized !== 'play');
  el.panelDocs.classList.toggle('hidden', normalized !== 'docs');
  el.panelLoad.classList.toggle('hidden', normalized !== 'load');
  el.panelTerminal.classList.toggle('hidden', normalized !== 'terminal');

  if (normalized === 'assets') {
    assetsCtrl.refreshAssetList(true);
  } else if (normalized === 'docs' && state.studioReady && state.project) {
    docsCtrl.refreshGameDocs(true);
  } else if (normalized === 'load') {
    renderLoadTabExamples();
  } else if (normalized === 'terminal') {
    setTimeout(() => {
      try { fitAddon.fit(); } catch (_) {}
      if (ptyCtrl) {
        Atomics.store(ptyCtrl, PTY_COLS, xterm.cols || 80);
        Atomics.store(ptyCtrl, PTY_ROWS, xterm.rows || 24);
      }
    }, 20);
  }
  syncFocusIcons();
}

function listSourceCodeFiles() {
  if (!state.project) return [];
  return Object.keys(state.project.textFiles).filter(isCodeEditorFile).sort();
}

function listAllGameAssets() {
  if (!state.project) return [];
  const map = new Map();
  const enc = new TextEncoder();

  for (const [path, meta] of Object.entries(state.project.binaryFiles || {})) {
    map.set(path, {
      path,
      size: (meta && meta.size) || 0,
      isCache: path.startsWith('.citrine/'),
      isTextAsset: false,
    });
  }

  for (const [path, content] of Object.entries(state.project.textFiles || {})) {
    if (isGameAssetPath(path)) {
      map.set(path, {
        path,
        size: enc.encode(content || '').byteLength,
        isCache: path.startsWith('.citrine/'),
        isTextAsset: true,
      });
    }
  }

  return Array.from(map.values()).sort((a, b) => {
    if (a.isCache !== b.isCache) return a.isCache ? 1 : -1;
    return a.path.localeCompare(b.path);
  });
}

function getOptionalExtrasInfo() {
  const proj = state.project;
  if (!proj || !proj.exampleId || proj.mountedExtras) return null;
  const ex = CITRINE_EXAMPLES.find((e) => e.id === proj.exampleId);
  if (!ex || !Array.isArray(ex.optionalAssets) || ex.optionalAssets.length === 0) return null;
  const extraBytes = ex.optionalAssets.reduce((acc, a) => acc + (a.size || 0), 0);
  const label =
    ex.id === 'advanced/01_optical_music_player'
      ? `+ Full Album (${formatBytes(extraBytes)})`
      : `+ ${ex.optionalAssets.length} Extra Assets (${formatBytes(extraBytes)})`;
  return {
    available: true,
    label,
    tooltip: `Download & mount ${ex.optionalAssets.length} additional showcase assets (${formatBytes(extraBytes)}) into this workspace`,
  };
}

const inspectorCtrl = new HardwareInspectorController(el.panelCompile, {
  compileAndInspect: (sym, cnt) => compileCurrentWorkspace(sym, cnt),
  bootLastElf: () => quickBootCompiledElf(),
  getReleaseMode: () => Boolean(state.project && state.project.discConfig && state.project.discConfig.release),
  setReleaseMode: (val) => {
    if (!state.project) return;
    const rel = Boolean(val);
    state.project.discConfig = Object.assign({}, state.project.discConfig, { release: rel });
    const isoRelChk = document.getElementById('iso-cfg-release');
    if (isoRelChk) isoRelChk.checked = rel;
    scheduleAutosave();
  },
  openCompilerLogs: () => openCompilerLogModal(),
  getFocusIconClass: () => getRightFocusIconClass(),
});

const assetsCtrl = new AssetWorkbenchController(el.panelAssets, {
  listGameAssets: () => listAllGameAssets(),
  deleteAsset: (relPath) => removeFileFromProject(relPath),
  getOptionalExtrasInfo: () => getOptionalExtrasInfo(),
  mountOptionalExtras: () => mountOptionalExampleAssets(),
  openCc0Modal: () => openCc0Modal(),
  triggerUpload: () => el.inpUploadAssets.click(),
  getFocusIconClass: () => getRightFocusIconClass(),
  copySnippet: async (code) => {
    try {
      await navigator.clipboard.writeText(code);
      setStatusBadge('ready', 'Copied Citrine asset snippet!');
    } catch (_) {}
  },
  inspectAsset: async (relPath, opts = {}) => {
    const fileBytes = await getProjectFileBytes(relPath);
    return await callWorker('inspect-asset', {
      path: relPath,
      fileBytes,
      frameIndex: opts.frameIndex || 0,
      pageIndex: opts.pageIndex || 0,
    });
  },
  convertAsset: async (relPath, kind, options) => {
    startBuildOperation(`Converting ${relPath} → ${kind.toUpperCase()}`);
    showProgress(`Converting ${relPath} → ${kind.toUpperCase()}…`, 60, 'Embedded FFmpeg');
    setStatusBadge('running', `Converting ${relPath}…`);
    try {
      const inputBytes = await getProjectFileBytes(relPath);
      const res = await callWorker('convert-asset', {
        inputPath: relPath,
        inputBytes,
        kind,
        options,
      });
      if (!res || !res.ok) {
        const errMsg = (res && res.error) || 'Asset conversion failed';
        finishBuildOperation(false, errMsg);
        setStatusBadge('error', 'Conversion Failed');
        xterm.writeln(`\r\n\x1b[31m[Convert Error] ${errMsg}\x1b[0m`);
        return;
      }
      const outRel = res.relOutputPath;
      await writeBinaryAsset(state.project.id, outRel, res.outputBytesData);
      state.project.binaryFiles[outRel] = { size: res.outputBytesData.byteLength };

      if (Array.isArray(res.companionFiles)) {
        for (const cf of res.companionFiles) {
          await writeBinaryAsset(state.project.id, cf.path, cf.bytes);
          state.project.binaryFiles[cf.path] = { size: cf.bytes.byteLength };
        }
      }
      await saveProjectRecord(state.project);
      finishBuildOperation(true, `Built ${outRel}`);
      setStatusBadge('ready', `Built ${outRel} (${res.elapsed_ms} ms)`);
      assetsCtrl.refreshAssetList(false);
      await assetsCtrl.openAsset(outRel);
    } finally {
      hideProgress();
    }
  },
});

const isoStudioCtrl = new IsoStudioController(el.panelIso, {
  getDiscConfig: () =>
    (state.project && state.project.discConfig) || {
      mediaType: state.settings.defaultMedia,
      loose: !state.settings.packPak,
      release: state.settings.releaseMode,
    },
  setDiscConfig: (cfg) => {
    if (!state.project) return;
    state.project.discConfig = Object.assign({}, state.project.discConfig, cfg);
    if (cfg && Object.prototype.hasOwnProperty.call(cfg, 'release')) {
      const compRelChk = document.getElementById('compile-chk-release');
      if (compRelChk) compRelChk.checked = Boolean(cfg.release);
    }
    scheduleAutosave();
  },
  buildIso: () => buildAndDownloadIso(false),
  downloadLastIso: () => downloadBuiltIsoNow(),
  playLastIso: () => playExistingOrBuildIso(),
  getFocusIconClass: () => getRightFocusIconClass(),
});

const emulatorCtrl = new EmulatorStudioController(el.panelPlay, {
  buildAndPlayIso: () => buildAndPlayIso(),
  getFocusIconClass: () => getRightFocusIconClass(),
  onEscapeFocus: () => {
    try { editorView.focus(); } catch (_) {}
  },
  onStatus: (kind, text) => setStatusBadge(kind, text),
});

const docsCtrl = new DocsViewerController(el.panelDocs, {
  getFocusIconClass: () => getRightFocusIconClass(),
  extractGameDocs: async (opts) => {
    if (!state.studioReady || !state.project) return null;
    const includeClibs = Boolean(opts && opts.includeClibs);
    if (state.project.localDiskMounted) {
      try {
        const resp = await fetch(`./api/local-project/docs?clibs=${includeClibs ? '1' : '0'}`, {
          cache: 'no-store',
          credentials: 'same-origin',
        });
        if (resp.ok) {
          const localBundle = await resp.json();
          if (localBundle && localBundle.ok) return localBundle;
        }
      } catch (_) {}
    }
    const codeOnlyMap = {};
    for (const k of listSourceCodeFiles()) {
      codeOnlyMap[k] = state.project.textFiles[k];
    }
    return await callWorker('extract-docs', {
      files: codeOnlyMap,
      clean: true,
      projectName: state.project.name,
      entry: state.project.entry || 'main.cr',
      includeClibs,
    });
  },
  jumpToSource: async (relFile, lineNumber) => {
    if (!state.project || !relFile) return;
    let targetFile = relFile;
    if (state.project.textFiles[targetFile] === undefined) {
      const match = listSourceCodeFiles().find((k) => k === relFile || k.endsWith(`/${relFile}`));
      if (match) targetFile = match;
    }
    if (state.project.textFiles[targetFile] === undefined) return;
    if (state.focusMode === 'right') setFocusMode('none');
    await openFileInStudio(targetFile);
    const totalLines = editorView.state.doc.lines;
    const clampedLine = Math.max(1, Math.min(totalLines, Number(lineNumber) || 1));
    const lineInfo = editorView.state.doc.line(clampedLine);
    editorView.dispatch({
      selection: { anchor: lineInfo.from, head: lineInfo.from },
      effects: EditorView.scrollIntoView(lineInfo.from, { y: 'center' }),
    });
    editorView.focus();
  },
  openAsset: async (assetRef) => {
    if (!state.project || !assetRef) return;
    const allPaths = listAllGameAssets().map((a) => a.path);
    const clean = String(assetRef).replace(/^\.?\//, '');
    const match =
      allPaths.find((p) => p === clean) ||
      allPaths.find((p) => p === `assets/${clean}`) ||
      allPaths.find((p) => p.endsWith(`/${clean}`) || p.endsWith(clean));
    if (match) {
      switchRightPanel('assets');
      await assetsCtrl.openAsset(match);
    } else {
      setStatusBadge('ready', `Referenced disc path: ${clean}`);
    }
  },
  copyText: async (txt) => {
    try {
      await navigator.clipboard.writeText(txt);
      setStatusBadge('ready', 'Copied documentation snippet!');
    } catch (_) {}
  },
});

// -----------------------------------------------------------------------------
// 7. Tab 1 (`Files`): Hierarchical Collapsible Source Code Tree
// -----------------------------------------------------------------------------
function buildSourceFolderTree(paths) {
  const root = { name: '', fullPath: '', folders: new Map(), files: [] };
  for (const relPath of paths) {
    const parts = relPath.split('/').filter(Boolean);
    if (parts.length === 0) continue;
    let node = root;
    let prefix = '';
    for (let i = 0; i < parts.length - 1; i++) {
      const seg = parts[i];
      prefix = prefix ? `${prefix}/${seg}` : seg;
      if (!node.folders.has(seg)) {
        node.folders.set(seg, { name: seg, fullPath: prefix, folders: new Map(), files: [] });
      }
      node = node.folders.get(seg);
    }
    node.files.push({ name: parts[parts.length - 1], fullPath: relPath });
  }
  return root;
}

function countSubtreeFiles(node) {
  let total = node.files.length;
  for (const child of node.folders.values()) {
    total += countSubtreeFiles(child);
  }
  return total;
}

function renderFilesTreeTab() {
  if (!state.project || !el.panelFiles) return;
  const sourcePaths = listSourceCodeFiles();
  const root = buildSourceFolderTree(sourcePaths);
  const focusIcon = getRightFocusIconClass();
  const enc = new TextEncoder();

  const renderNodeHtml = (node, depth) => {
    let html = '';
    const sortedFolders = Array.from(node.folders.values()).sort((a, b) => a.name.localeCompare(b.name));
    for (const folder of sortedFolders) {
      const collapsed = state.collapsedFolders.has(folder.fullPath);
      const pad = depth * 14 + 8;
      const count = countSubtreeFiles(folder);
      html += `
        <div class="ftree-folder-row" data-toggle-folder="${escHtml(folder.fullPath)}" style="padding-left:${pad}px" title="${escHtml(folder.fullPath)}/ (${count} file${count === 1 ? '' : 's'})">
          <div class="ftree-left">
            <i class="fa-solid ${collapsed ? 'fa-chevron-right' : 'fa-chevron-down'}" style="width:10px;font-size:0.62rem"></i>
            <i class="fa-solid ${collapsed ? 'fa-folder' : 'fa-folder-open'}"></i>
            <span class="ftree-name"><strong>${escHtml(folder.name)}</strong></span>
          </div>
          <div class="ftree-right">
            <span class="ftree-size">${count}</span>
          </div>
        </div>
      `;
      if (!collapsed) {
        html += renderNodeHtml(folder, depth + 1);
      }
    }

    const sortedFiles = node.files.slice().sort((a, b) => a.name.localeCompare(b.name));
    for (const f of sortedFiles) {
      const pad = depth * 14 + 14;
      const isActive = f.fullPath === state.activeFile;
      const isEntry = f.fullPath === state.project.entry;
      const isCr = f.fullPath.endsWith('.cr');
      const sz = formatBytes(enc.encode(state.project.textFiles[f.fullPath] || '').byteLength);
      const iconCls = getSourceFileIconClass(f.fullPath);

      html += `
        <div class="ftree-file-row ${isActive ? 'active' : ''}" data-open-source="${escHtml(f.fullPath)}" style="padding-left:${pad}px" title="${escHtml(f.fullPath)}${isEntry ? ' (Main BOOT.ELF Entry)' : ''} • ${sz}">
          <div class="ftree-left">
            <i class="${iconCls}"></i>
            <span class="ftree-name">${escHtml(f.name)}</span>
          </div>
          <div class="ftree-right">
            ${
              isEntry
                ? `<span class="ftree-act-btn is-entry" title="Active BOOT.ELF entry file"><i class="fa-solid fa-star"></i></span>`
                : isCr
                ? `<button type="button" class="ftree-act-btn" data-set-entry="${escHtml(f.fullPath)}" title="Set ${escHtml(f.fullPath)} as BOOT.ELF entry file"><i class="fa-regular fa-star"></i></button>`
                : ''
            }
            <button type="button" class="ftree-act-btn" data-rename-source="${escHtml(f.fullPath)}" title="Rename or move ${escHtml(f.fullPath)}">
              <i class="fa-solid fa-pen"></i>
            </button>
            ${
              !isEntry
                ? `<button type="button" class="ftree-act-btn" data-del-source="${escHtml(f.fullPath)}" title="Delete ${escHtml(f.fullPath)}"><i class="fa-solid fa-trash-can"></i></button>`
                : ''
            }
            <span class="ftree-size">${sz}</span>
          </div>
        </div>
      `;
    }
    return html;
  };

  let inlineFormHtml = '';
  if (state.filesInlinePrompt) {
    const p = state.filesInlinePrompt;
    const label =
      p.mode === 'rename'
        ? `Rename ${p.targetPath}:`
        : p.mode === 'new-folder'
        ? 'New folder/file path:'
        : 'New file path:';
    inlineFormHtml = `
      <form id="files-inline-form" class="subtab-bar" style="border-bottom-style:dashed">
        <span class="wb-meta">${escHtml(label)}</span>
        <input id="files-inline-input" type="text" class="compact-search" style="flex:1" value="${escHtml(p.defaultVal)}" autocomplete="off" spellcheck="false" />
        <button type="submit" class="export-btn mini-btn export-btn-primary">Apply</button>
        <button type="button" id="files-inline-cancel" class="export-btn mini-btn">Cancel</button>
      </form>
    `;
  } else if (state.cBridgeScaffoldOpen) {
    inlineFormHtml = `
      <form id="files-c-scaffold-form" class="subtab-bar" style="border-bottom-style:dashed;flex-wrap:wrap;gap:0.35rem">
        <select id="files-c-scaffold-kind" class="compact-search" title="Choose C17 or C++17 + extern &quot;C&quot; bridge template">
          <option value="c" ${state.cBridgeScaffoldKind === 'c' ? 'selected' : ''}>Pure C17 (.h + .c + Crystal lib)</option>
          <option value="cpp" ${state.cBridgeScaffoldKind === 'cpp' ? 'selected' : ''}>C++17 + extern "C" Bridge (.cpp + _c_api.h + Crystal lib)</option>
        </select>
        <input id="files-c-scaffold-name" type="text" class="compact-search" style="flex:1;min-width:110px" value="dsp_filter" placeholder="module_name" autocomplete="off" spellcheck="false" />
        <button type="submit" class="export-btn mini-btn export-btn-primary">Scaffold</button>
        <button type="button" id="files-c-scaffold-cancel" class="export-btn mini-btn">Cancel</button>
      </form>
    `;
  }

  el.panelFiles.innerHTML = `
    <div class="files-shell">
      <div class="subtab-bar">
        <div class="subtab-bar-group">
          <button type="button" id="files-btn-new-file" class="export-btn mini-btn icon-btn" title="Create a new Crystal (.cr), C/C++ (.c/.cpp/.h/.hpp), or text file">
            <i class="fa-solid fa-file-circle-plus"></i>
            <span>+ File</span>
          </button>
          <button type="button" id="files-btn-new-folder" class="export-btn mini-btn icon-btn" title="Create a new folder &amp; source file (e.g. src/scenes/menu.cr or c_src/math.c)">
            <i class="fa-solid fa-folder-plus"></i>
            <span>+ Folder</span>
          </button>
          <button type="button" id="files-btn-new-c-bridge" class="export-btn mini-btn icon-btn" title="Scaffold a PS2 MIPS R5900 C17 module or C++17 class + extern &quot;C&quot; bridge header + Crystal @[Link] lib binding">
            <i class="fa-solid fa-code"></i>
            <span>+ C / C++</span>
          </button>
          <button type="button" id="files-btn-upload" class="export-btn mini-btn icon-btn" title="Upload local .cr, .c, .cpp, .h, .hpp, .md, .txt, or .yml source files">
            <i class="fa-solid fa-file-arrow-up"></i>
            <span>Upload</span>
          </button>
        </div>
        <div class="subtab-bar-group">
          <button type="button" id="files-btn-collapse-all" class="export-btn mini-btn icon-btn" title="Expand / collapse all folders">
            <i class="fa-solid fa-sitemap"></i>
          </button>
          <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="files" title="Toggle Files Tab Focus Mode (Esc to exit)">
            <i class="${escHtml(focusIcon)}"></i>
          </button>
        </div>
      </div>
      ${inlineFormHtml}
      <div class="files-tree-scroll" role="tree" aria-label="Source Code File Tree">
        ${renderNodeHtml(root, 0)}
      </div>
      <div class="files-footer-note">
        <span>${sourcePaths.length} source/text file(s)</span>
        <span title="Game textures, 3D models, fonts, audio &amp; video live in the Assets tab">Entry: <code>${escHtml(state.project.entry || 'main.cr')}</code></span>
      </div>
    </div>
  `;

  el.panelFiles.querySelector('#files-btn-new-file').addEventListener('click', () => {
    state.cBridgeScaffoldOpen = false;
    state.filesInlinePrompt = { mode: 'new-file', defaultVal: 'src/helper.cr' };
    renderFilesTreeTab();
    const inp = el.panelFiles.querySelector('#files-inline-input');
    if (inp) { inp.focus(); inp.select(); }
  });

  el.panelFiles.querySelector('#files-btn-new-folder').addEventListener('click', () => {
    state.cBridgeScaffoldOpen = false;
    state.filesInlinePrompt = { mode: 'new-folder', defaultVal: 'src/entities/actor.cr' };
    renderFilesTreeTab();
    const inp = el.panelFiles.querySelector('#files-inline-input');
    if (inp) { inp.focus(); inp.select(); }
  });

  el.panelFiles.querySelector('#files-btn-new-c-bridge').addEventListener('click', () => {
    state.filesInlinePrompt = null;
    state.cBridgeScaffoldOpen = !state.cBridgeScaffoldOpen;
    renderFilesTreeTab();
    const inp = el.panelFiles.querySelector('#files-c-scaffold-name');
    if (inp) { inp.focus(); inp.select(); }
  });

  el.panelFiles.querySelector('#files-btn-upload').addEventListener('click', () => {
    el.inpUploadSource.click();
  });

  el.panelFiles.querySelector('#files-btn-collapse-all').addEventListener('click', () => {
    if (state.collapsedFolders.size > 0) {
      state.collapsedFolders.clear();
    } else {
      const collectFolders = (n) => {
        for (const child of n.folders.values()) {
          state.collapsedFolders.add(child.fullPath);
          collectFolders(child);
        }
      };
      collectFolders(root);
    }
    renderFilesTreeTab();
  });

  const inlineForm = el.panelFiles.querySelector('#files-inline-form');
  if (inlineForm) {
    const inp = el.panelFiles.querySelector('#files-inline-input');
    el.panelFiles.querySelector('#files-inline-cancel').addEventListener('click', () => {
      state.filesInlinePrompt = null;
      renderFilesTreeTab();
    });
    inlineForm.addEventListener('submit', async (e) => {
      e.preventDefault();
      let val = (inp.value || '').trim().replace(/\\/g, '/').replace(/^\/+/, '');
      const promptState = state.filesInlinePrompt;
      state.filesInlinePrompt = null;
      if (!val) {
        renderFilesTreeTab();
        return;
      }
      if (val.endsWith('/')) val += 'init.cr';
      if (!val.includes('.')) val += '.cr';

      if (promptState.mode === 'rename' && promptState.targetPath) {
        await renameSourceFile(promptState.targetPath, val);
      } else {
        await createNewSourceFile(val);
      }
    });
  }

  const cScaffoldForm = el.panelFiles.querySelector('#files-c-scaffold-form');
  if (cScaffoldForm) {
    const kindSel = el.panelFiles.querySelector('#files-c-scaffold-kind');
    const nameInp = el.panelFiles.querySelector('#files-c-scaffold-name');
    kindSel.addEventListener('change', () => {
      state.cBridgeScaffoldKind = kindSel.value === 'c' ? 'c' : 'cpp';
    });
    el.panelFiles.querySelector('#files-c-scaffold-cancel').addEventListener('click', () => {
      state.cBridgeScaffoldOpen = false;
      renderFilesTreeTab();
    });
    cScaffoldForm.addEventListener('submit', async (e) => {
      e.preventDefault();
      const kind = kindSel.value === 'c' ? 'c' : 'cpp';
      const rawName = (nameInp.value || 'dsp_filter').trim();
      state.cBridgeScaffoldKind = kind;
      state.cBridgeScaffoldOpen = false;
      await scaffoldCOrCppBridgeModule(rawName, kind);
    });
  }

  el.panelFiles.querySelectorAll('[data-toggle-folder]').forEach((row) => {
    row.addEventListener('click', () => {
      const fp = row.dataset.toggleFolder;
      if (state.collapsedFolders.has(fp)) state.collapsedFolders.delete(fp);
      else state.collapsedFolders.add(fp);
      renderFilesTreeTab();
    });
  });

  el.panelFiles.querySelectorAll('[data-open-source]').forEach((row) => {
    row.addEventListener('click', (e) => {
      const setEntryBtn = e.target.closest('[data-set-entry]');
      if (setEntryBtn) {
        e.stopPropagation();
        state.project.entry = setEntryBtn.dataset.setEntry;
        el.entryIndicator.textContent = `Entry: ${state.project.entry}`;
        scheduleAutosave();
        renderFileTabs();
        renderFilesTreeTab();
        return;
      }
      const renBtn = e.target.closest('[data-rename-source]');
      if (renBtn) {
        e.stopPropagation();
        const targetPath = renBtn.dataset.renameSource;
        state.filesInlinePrompt = { mode: 'rename', targetPath, defaultVal: targetPath };
        renderFilesTreeTab();
        const inp = el.panelFiles.querySelector('#files-inline-input');
        if (inp) { inp.focus(); inp.select(); }
        return;
      }
      const delBtn = e.target.closest('[data-del-source]');
      if (delBtn) {
        e.stopPropagation();
        removeFileFromProject(delBtn.dataset.delSource);
        return;
      }
      openFileInStudio(row.dataset.openSource);
    });
  });
}

function defaultBoilerplateForNewPath(cleanPath) {
  const lower = cleanPath.toLowerCase();
  const base = cleanPath.includes('/') ? cleanPath.slice(cleanPath.lastIndexOf('/') + 1) : cleanPath;
  const stem = base.replace(/\.[^.]+$/, '').replace(/[^A-Za-z0-9_]/g, '_') || 'module';
  if (lower.endsWith('.h')) {
    return [
      '#pragma once',
      '#include <stdint.h>',
      '',
      '#ifdef __cplusplus',
      'extern "C" {',
      '#endif',
      '',
      `int32_t ${stem}_compute(int32_t x);`,
      '',
      '#ifdef __cplusplus',
      '}',
      '#endif',
      '',
    ].join('\n');
  }
  if (/\.(?:hh|hpp|hxx|inl)$/.test(lower)) {
    const cls = stem
      .split('_')
      .filter(Boolean)
      .map((s) => s[0].toUpperCase() + s.slice(1))
      .join('') || 'Module';
    return [
      '#pragma once',
      '#include <cstdint>',
      '',
      `class ${cls} {`,
      'public:',
      `  ${cls}() = default;`,
      '  int32_t step(int32_t x) const { return x; }',
      '};',
      '',
    ].join('\n');
  }
  if (lower.endsWith('.c')) {
    return [
      '#include <stdint.h>',
      '',
      `int32_t ${stem}_compute(int32_t x) {`,
      '  return x * 2;',
      '}',
      '',
    ].join('\n');
  }
  if (/\.(?:cc|cpp|cxx)$/.test(lower)) {
    return [
      '#include <cstdint>',
      '',
      'extern "C" {',
      '',
      `int32_t ${stem}_compute(int32_t x) {`,
      '  return x * 2;',
      '}',
      '',
      '} // extern "C"',
      '',
    ].join('\n');
  }
  return `# ${cleanPath}\n`;
}

async function scaffoldCOrCppBridgeModule(rawName, kind = 'cpp') {
  if (!state.project) return;
  const snake =
    String(rawName || 'dsp_filter')
      .trim()
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '_')
      .replace(/^_+|_+$/g, '') || 'dsp_filter';
  const camel =
    snake
      .split('_')
      .filter(Boolean)
      .map((w) => w[0].toUpperCase() + w.slice(1))
      .join('') || 'DspFilter';

  let openTarget = '';
  if (kind === 'c') {
    const hdrPath = `c_src/${snake}.h`;
    const srcPath = `c_src/${snake}.c`;
    const crPath = `src/${snake}_lib.cr`;
    if (state.project.textFiles[hdrPath] === undefined) {
      state.project.textFiles[hdrPath] = [
        '#pragma once',
        '#include <stdint.h>',
        '',
        `int32_t ${snake}_mix(int32_t a, int32_t b);`,
        `float ${snake}_gain(float sample, float gain);`,
        '',
      ].join('\n');
    }
    if (state.project.textFiles[srcPath] === undefined) {
      state.project.textFiles[srcPath] = [
        `#include "${snake}.h"`,
        '#include <math.h>',
        '',
        `int32_t ${snake}_mix(int32_t a, int32_t b) {`,
        '  return (a + b) >> 1;',
        '}',
        '',
        `float ${snake}_gain(float sample, float gain) {`,
        '  return tanhf ? (sample * gain) : (sample * gain);',
        '}',
        '',
      ].join('\n');
    }
    if (state.project.textFiles[crPath] === undefined) {
      state.project.textFiles[crPath] = [
        `# Crystal C-ABI binding for ${srcPath} (compiled in-process via Clang 24 → PS2 MIPS R5900)`,
        `@[Link(sources: ["${srcPath}"], cflags: "-O2 -I c_src")]`,
        `lib Lib${camel}`,
        `  fun mix = ${snake}_mix(a : Int32, b : Int32) : Int32`,
        `  fun gain = ${snake}_gain(sample : Float32, gain : Float32) : Float32`,
        'end',
        '',
      ].join('\n');
    }
    openTarget = srcPath;
  } else {
    const hdrPath = `c_src/${snake}_c_api.h`;
    const cppPath = `c_src/${snake}.cpp`;
    const crPath = `src/${snake}_lib.cr`;
    if (state.project.textFiles[hdrPath] === undefined) {
      state.project.textFiles[hdrPath] = [
        '#pragma once',
        '#include <stdint.h>',
        '',
        '// Plain C bridge header exposing C++17 classes to Crystal `lib` blocks',
        '#ifdef __cplusplus',
        'extern "C" {',
        '#endif',
        '',
        `typedef struct ${camel}Handle ${camel}Handle;`,
        '',
        `${camel}Handle *${snake}_create(float gain);`,
        `float ${snake}_process(${camel}Handle *h, float sample);`,
        `void ${snake}_destroy(${camel}Handle *h);`,
        '',
        '#ifdef __cplusplus',
        '}',
        '#endif',
        '',
      ].join('\n');
    }
    if (state.project.textFiles[cppPath] === undefined) {
      state.project.textFiles[cppPath] = [
        `#include "${snake}_c_api.h"`,
        '#include <new>',
        '',
        'namespace {',
        `class ${camel} {`,
        'public:',
        `  explicit ${camel}(float gain) : gain_(gain), prev_(0.0f) {}`,
        '  float process(float x) {',
        '    const float y = (x * gain_) + (prev_ * 0.25f);',
        '    prev_ = y;',
        '    return y;',
        '  }',
        '',
        'private:',
        '  float gain_;',
        '  float prev_;',
        '};',
        '} // namespace',
        '',
        'extern "C" {',
        '',
        `${camel}Handle *${snake}_create(float gain) {`,
        `  return reinterpret_cast<${camel}Handle *>(new ${camel}(gain));`,
        '}',
        '',
        `float ${snake}_process(${camel}Handle *h, float sample) {`,
        `  return h ? reinterpret_cast<${camel} *>(h)->process(sample) : 0.0f;`,
        '}',
        '',
        `void ${snake}_destroy(${camel}Handle *h) {`,
        `  delete reinterpret_cast<${camel} *>(h);`,
        '}',
        '',
        '} // extern "C"',
        '',
      ].join('\n');
    }
    if (state.project.textFiles[crPath] === undefined) {
      state.project.textFiles[crPath] = [
        `# Crystal C-ABI binding to C++17 via extern "C" bridge header (${hdrPath})`,
        `@[Link(sources: ["${cppPath}"], cflags: "-O2 -I c_src")]`,
        `lib Lib${camel}`,
        '  type Handle = Void*',
        `  fun create = ${snake}_create(gain : Float32) : Handle`,
        `  fun process = ${snake}_process(h : Handle, sample : Float32) : Float32`,
        `  fun destroy = ${snake}_destroy(h : Handle) : Void`,
        'end',
        '',
      ].join('\n');
    }
    openTarget = cppPath;
  }

  state.collapsedFolders.delete('c_src');
  state.collapsedFolders.delete('src');
  await saveProjectRecord(state.project);
  if (!state.openTabs.includes(`src/${snake}_lib.cr`)) {
    state.openTabs.push(`src/${snake}_lib.cr`);
  }
  await openFileInStudio(openTarget);
  setStatusBadge('ready', `Scaffolded ${kind === 'c' ? 'C17' : 'C++17 extern "C"'} bridge (${snake})`);
}

async function createNewSourceFile(relPath, initialContent = null) {
  if (!state.project) return;
  const clean = String(relPath || '').trim().replace(/\\/g, '/').replace(/^\/+/, '');
  if (!clean) return;
  if (state.project.textFiles[clean] === undefined) {
    state.project.textFiles[clean] = initialContent != null ? initialContent : defaultBoilerplateForNewPath(clean);
    await saveProjectRecord(state.project);
  }
  // Ensure parent folders are expanded
  const parts = clean.split('/');
  let pfx = '';
  for (let i = 0; i < parts.length - 1; i++) {
    pfx = pfx ? `${pfx}/${parts[i]}` : parts[i];
    state.collapsedFolders.delete(pfx);
  }
  await openFileInStudio(clean);
}

async function renameSourceFile(oldPath, newPath) {
  if (!state.project || oldPath === newPath || state.project.textFiles[oldPath] === undefined) {
    renderFilesTreeTab();
    return;
  }
  state.project.textFiles[newPath] = state.project.textFiles[oldPath];
  delete state.project.textFiles[oldPath];
  if (state.project.entry === oldPath) {
    state.project.entry = newPath;
    el.entryIndicator.textContent = `Entry: ${newPath}`;
  }
  state.openTabs = state.openTabs.map((t) => (t === oldPath ? newPath : t));
  if (state.activeFile === oldPath) state.activeFile = newPath;
  await saveProjectRecord(state.project);
  await openFileInStudio(state.activeFile);
}

// -----------------------------------------------------------------------------
// 8. Tab 6 (`Load`) & Sectioned `Open Example` Modal (`Basic` vs `Advanced`)
// -----------------------------------------------------------------------------
function getBasicExamplesCount() {
  return CITRINE_EXAMPLES.filter((e) => e.category === 'basic').length;
}

function getAdvancedExamplesCount() {
  return CITRINE_EXAMPLES.filter((e) => e.category === 'advanced').length;
}

function openExamplesModal(initialCategory = null) {
  if (!el.examplesModal) return;
  if (initialCategory === 'basic' || initialCategory === 'advanced') {
    if (state.examplesCategory !== initialCategory) {
      state.examplesCategory = initialCategory;
      state.examplesTier = 'ALL';
    }
  } else if (state.project && state.project.exampleId) {
    const curEx = CITRINE_EXAMPLES.find((e) => e.id === state.project.exampleId);
    if (curEx && (curEx.category === 'basic' || curEx.category === 'advanced') && !state.examplesQuery) {
      if (state.examplesCategory !== curEx.category) {
        state.examplesCategory = curEx.category;
        state.examplesTier = 'ALL';
      }
    }
  }
  if (el.examplesSearch && el.examplesSearch.value !== state.examplesQuery) {
    el.examplesSearch.value = state.examplesQuery;
  }
  renderExamplesModal();
  el.examplesModal.classList.remove('hidden');
  if (el.examplesSearch) {
    setTimeout(() => el.examplesSearch.focus(), 10);
  }
}

function closeExamplesModal() {
  if (el.examplesModal) {
    el.examplesModal.classList.add('hidden');
  }
}

function matchesExampleSearch(ex, queryLower) {
  if (!queryLower) return true;
  return (
    ex.id.toLowerCase().includes(queryLower) ||
    ex.title.toLowerCase().includes(queryLower) ||
    ex.summary.toLowerCase().includes(queryLower) ||
    ex.tier.toLowerCase().includes(queryLower) ||
    (ex.badge && ex.badge.toLowerCase().includes(queryLower))
  );
}

function renderExamplesModal() {
  if (!el.examplesModal || !el.examplesContent || !el.examplesGroupBar) return;

  const q = (state.examplesQuery || '').trim().toLowerCase();
  const basicAll = CITRINE_EXAMPLES.filter((e) => e.category === 'basic');
  const advAll = CITRINE_EXAMPLES.filter((e) => e.category === 'advanced');
  const basicMatches = basicAll.filter((e) => matchesExampleSearch(e, q));
  const advMatches = advAll.filter((e) => matchesExampleSearch(e, q));

  if (el.examplesCntBasic) el.examplesCntBasic.textContent = String(basicMatches.length);
  if (el.examplesCntAdvanced) el.examplesCntAdvanced.textContent = String(advMatches.length);

  if (el.examplesTabBasic) {
    const isB = state.examplesCategory === 'basic';
    el.examplesTabBasic.classList.toggle('active', isB);
    el.examplesTabBasic.setAttribute('aria-selected', isB ? 'true' : 'false');
  }
  if (el.examplesTabAdvanced) {
    const isA = state.examplesCategory === 'advanced';
    el.examplesTabAdvanced.classList.toggle('active', isA);
    el.examplesTabAdvanced.setAttribute('aria-selected', isA ? 'true' : 'false');
  }

  const activeCategoryPool = state.examplesCategory === 'advanced' ? advAll : basicAll;
  const categoryTiers = ['ALL', ...Array.from(new Set(activeCategoryPool.map((e) => e.tier)))];
  if (!categoryTiers.includes(state.examplesTier)) {
    state.examplesTier = 'ALL';
  }

  const allLabel =
    state.examplesCategory === 'basic'
      ? `All Chapters (${basicMatches.length})`
      : `All Showcases (${advMatches.length})`;

  el.examplesGroupBar.innerHTML = categoryTiers
    .map((t) => {
      const cnt =
        t === 'ALL'
          ? (state.examplesCategory === 'advanced' ? advMatches.length : basicMatches.length)
          : activeCategoryPool.filter((e) => e.tier === t && matchesExampleSearch(e, q)).length;
      const lbl = t === 'ALL' ? allLabel : `${t} (${cnt})`;
      return `<button type="button" class="export-btn mini-btn ${state.examplesTier === t ? 'active' : ''}" data-ex-modal-tier="${escHtml(t)}">${escHtml(lbl)}</button>`;
    })
    .join('');

  el.examplesGroupBar.querySelectorAll('[data-ex-modal-tier]').forEach((btn) => {
    btn.addEventListener('click', () => {
      state.examplesTier = btn.dataset.exModalTier;
      renderExamplesModal();
    });
  });

  const filtered = activeCategoryPool.filter((ex) => {
    if (state.examplesTier !== 'ALL' && ex.tier !== state.examplesTier) return false;
    return matchesExampleSearch(ex, q);
  });

  if (el.examplesResultSummary) {
    const secName =
      state.examplesCategory === 'basic'
        ? 'Crystal 1.22 Book Order • Debug Terminal Output'
        : 'PS2 Functional Apps, Games & Hardware Showcases';
    el.examplesResultSummary.textContent = `${filtered.length} shown • ${secName}`;
  }

  if (filtered.length === 0) {
    const otherCat = state.examplesCategory === 'basic' ? 'advanced' : 'basic';
    const otherCnt = otherCat === 'basic' ? basicMatches.length : advMatches.length;
    el.examplesContent.innerHTML = `
      <div class="wb-loading">
        No matching ${escHtml(state.examplesCategory)} examples for <code>${escHtml(state.examplesQuery)}</code>.
        ${
          otherCnt > 0
            ? ` Found <strong>${otherCnt}</strong> match(es) in <button type="button" class="export-btn mini-btn mini-btn-accent" id="btn-switch-other-cat">${otherCat === 'basic' ? 'Basic Examples' : 'Advanced Examples'}</button>.`
            : ''
        }
      </div>
    `;
    const swBtn = el.examplesContent.querySelector('#btn-switch-other-cat');
    if (swBtn) {
      swBtn.addEventListener('click', () => {
        state.examplesCategory = otherCat;
        state.examplesTier = 'ALL';
        renderExamplesModal();
      });
    }
    return;
  }

  // Group filtered cards cleanly under their chapter / subsystem tier headings
  const grouped = new Map();
  for (const ex of filtered) {
    if (!grouped.has(ex.tier)) grouped.set(ex.tier, []);
    grouped.get(ex.tier).push(ex);
  }

  const sectionsHtml = [];
  for (const [tierTitle, items] of grouped.entries()) {
    const cardsHtml = items
      .map((ex) => {
        const binBytes = (ex.binaryAssets || []).reduce((s, a) => s + (a.size || 0), 0);
        const isCurrent = Boolean(state.project && state.project.exampleId === ex.id);
        const allFileKeys = Object.keys(ex.files);
        const crFilesCount = allFileKeys.filter((k) => k.endsWith('.cr')).length;
        const hasCpp = Boolean(ex.hasCpp || allFileKeys.some((k) => /\.(?:cc|cpp|cxx|hh|hpp|hxx)$/i.test(k)));
        const hasC = Boolean(!hasCpp && (ex.hasC || allFileKeys.some((k) => /\.(?:c|h)$/i.test(k))));
        const langTag = hasCpp ? ' • C++' : hasC ? ' • C' : '';
        const zeroBinTag = ex.category === 'basic' ? 'Debug puts' : 'GS 60 FPS';
        const metaText = `${crFilesCount} .cr${langTag} • ${binBytes > 0 ? formatBytes(binBytes) : zeroBinTag}${ex.usesMacroTools ? ' • Packer' : ''}`;
        return `
          <div class="example-card ${isCurrent ? 'is-active' : ''}" data-example-card="${escHtml(ex.id)}">
            <div>
              <div class="example-card-top">
                <span>${escHtml(ex.title)}</span>
                <span class="wb-badge" title="${escHtml(ex.tier)}">${escHtml(ex.badge || ex.tier)}</span>
              </div>
              <p class="example-card-desc" style="margin-top:0.25rem">${escHtml(ex.summary)}</p>
            </div>
            <div class="example-card-foot">
              <span title="${escHtml(metaText)}">${escHtml(metaText)}</span>
              <button type="button" class="export-btn mini-btn ${isCurrent ? '' : 'mini-btn-accent'} icon-btn" data-open-example="${escHtml(ex.id)}" title="${isCurrent ? 'Reset & reload fresh copy of this example' : `Load ${escHtml(ex.title)} into workspace`}">
                <i class="fa-solid ${isCurrent ? 'fa-rotate-right' : 'fa-folder-open'}"></i>
                <span>${isCurrent ? 'Reload' : 'Load Example'}</span>
              </button>
            </div>
          </div>
        `;
      })
      .join('');

    sectionsHtml.push(`
      <section class="examples-chapter-section">
        <div class="examples-chapter-head">
          <span>${escHtml(tierTitle)}</span>
          <span class="wb-badge">${items.length} example${items.length === 1 ? '' : 's'}</span>
        </div>
        <div class="examples-modal-grid">${cardsHtml}</div>
      </section>
    `);
  }

  el.examplesContent.innerHTML = sectionsHtml.join('');

  el.examplesContent.querySelectorAll('[data-open-example]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const ok = await loadExampleIntoWorkspace(btn.dataset.openExample);
      if (ok) {
        closeExamplesModal();
      }
    });
  });
}

function renderLoadTabShell() {
  if (!el.panelLoad) return;
  const focusIcon = getRightFocusIconClass();
  const savedPat = getSavedGitHubToken();
  const basicCnt = getBasicExamplesCount();
  const advCnt = getAdvancedExamplesCount();
  const totalCnt = CITRINE_EXAMPLES.length;

  el.panelLoad.innerHTML = `
    <div class="load-shell">
      <div class="subtab-bar">
        <div class="subtab-bar-group">
          <span class="wb-meta"><i class="fa-solid fa-folder-tree"></i> Workspace Source &amp; Project Loader</span>
        </div>
        <div class="subtab-bar-group">
          <button type="button" class="export-btn mini-btn icon-btn" data-focus-tab="load" title="Toggle Load Tab Focus Mode (Esc to exit)">
            <i class="${escHtml(focusIcon)}"></i>
          </button>
        </div>
      </div>

      <div id="load-current-workspace-card" class="load-current-card"></div>
      <div id="load-github-active-bar" class="load-github-active-bar hidden"></div>

      <div class="load-actions-strip">
        <div class="load-action-card load-action-featured">
          <div class="load-action-text">
            <strong>Open Example</strong>
            <span title="Browse ${basicCnt} Basic Crystal 1.22 language examples and ${advCnt} Advanced PS2 apps &amp; 3D showcases">${totalCnt} Basic &amp; Advanced PS2 examples</span>
          </div>
          <button type="button" id="btn-load-open-example-modal" class="export-btn mini-btn export-btn-primary icon-btn" title="Open the sectioned Basic &amp; Advanced Examples Catalog modal">
            <i class="fa-solid fa-book-open"></i>
            <span>Open Example</span>
          </button>
        </div>

        <div class="load-action-card">
          <div class="load-action-text">
            <strong>Pull from GitHub</strong>
            <span title="Pull any public or private Citrine PS2 repository directly from GitHub">Load <code>owner/repo</code> or URL</span>
          </div>
          <button type="button" id="btn-load-github-toggle" class="export-btn mini-btn icon-btn" title="Point Citrine Studio at a GitHub repository and pull its source &amp; assets">
            <i class="fa-brands fa-github"></i>
            <span>GitHub Repo</span>
          </button>
        </div>

        <div class="load-action-card">
          <div class="load-action-text">
            <strong>Upload Project .ZIP</strong>
            <span title="Extract a saved Citrine .zip project as the active workspace">Open a saved <code>.zip</code> workspace</span>
          </div>
          <button type="button" id="btn-load-upload-zip" class="export-btn mini-btn icon-btn" title="Select a .zip archive containing Crystal sources &amp; assets">
            <i class="fa-solid fa-file-zipper"></i>
            <span>Upload .ZIP</span>
          </button>
        </div>

        <div class="load-action-card">
          <div class="load-action-text">
            <strong>New Blank Project</strong>
            <span title="Start a clean 60 FPS PlayStation 2 game template">Clean 640×448 PS2 starter</span>
          </div>
          <button type="button" id="btn-load-new-blank" class="export-btn mini-btn icon-btn" title="Initialize a fresh PlayStation 2 game workspace">
            <i class="fa-solid fa-plus"></i>
            <span>New Blank</span>
          </button>
        </div>
      </div>

      <form id="load-github-form" class="load-github-form hidden">
        <div class="load-github-row">
          <i class="fa-brands fa-github load-github-icon" aria-hidden="true"></i>
          <input
            id="load-github-repo-input"
            type="text"
            class="compact-search load-github-repo-input"
            placeholder="owner/repo or https://github.com/sol-vin/solo_oasis_ps2"
            autocomplete="off"
            spellcheck="false"
          />
          <input
            id="load-github-ref-input"
            type="text"
            class="compact-search load-github-ref-input"
            placeholder="branch / tag (auto)"
            title="Optional branch, tag, or commit SHA (leave blank for repository default branch)"
            autocomplete="off"
            spellcheck="false"
          />
          <button
            type="button"
            id="btn-load-github-token-toggle"
            class="export-btn mini-btn icon-btn ${savedPat ? 'active' : ''}"
            title="Optional GitHub Personal Access Token (unlocks private repositories &amp; 5,000 req/hr API rate limits)"
          >
            <i class="fa-solid fa-key"></i>
            <span>Token</span>
          </button>
          <button type="submit" id="btn-load-github-submit" class="export-btn mini-btn export-btn-primary icon-btn" title="Pull repository from GitHub into active workspace">
            <i class="fa-solid fa-cloud-arrow-down"></i>
            <span>Pull Repo</span>
          </button>
          <button type="button" id="load-github-cancel" class="export-btn mini-btn">Cancel</button>
        </div>
        <div id="load-github-token-row" class="load-github-token-row hidden">
          <span class="wb-meta"><i class="fa-solid fa-lock"></i> GitHub Token (optional, stored locally):</span>
          <input
            id="load-github-token-input"
            type="password"
            class="compact-search"
            style="flex:1"
            placeholder="ghp_… or github_pat_… (leave empty for public repos)"
            value="${escHtml(savedPat)}"
            autocomplete="off"
          />
        </div>
        <div id="load-github-error" class="load-github-error hidden" role="alert"></div>
      </form>

      <form id="load-blank-form" class="subtab-bar hidden" style="border-bottom-style:dashed">
        <span class="wb-meta">Project Title:</span>
        <input id="load-blank-name-input" type="text" class="compact-search" style="flex:1" value="My PlayStation 2 Game" autocomplete="off" />
        <button type="submit" class="export-btn mini-btn export-btn-primary">Create Workspace</button>
        <button type="button" id="load-blank-cancel" class="export-btn mini-btn">Cancel</button>
      </form>

      <div class="load-catalog-glance">
        <div class="load-glance-box">
          <div>
            <div class="load-glance-head">
              <span><i class="fa-solid fa-gem"></i> Basic Examples</span>
              <span class="wb-badge">${basicCnt} Chapters 1–13</span>
            </div>
            <p class="load-glance-desc" style="margin-top:0.22rem">One Crystal 1.22 language feature per example in official book order with debug terminal <code>puts</code> output.</p>
          </div>
          <div>
            <button type="button" id="btn-load-browse-basic" class="export-btn mini-btn mini-btn-accent icon-btn">
              <i class="fa-solid fa-list-ol"></i>
              <span>Browse Basic (${basicCnt})</span>
            </button>
          </div>
        </div>

        <div class="load-glance-box">
          <div>
            <div class="load-glance-head">
              <span><i class="fa-solid fa-gamepad"></i> Advanced Examples</span>
              <span class="wb-badge">${advCnt} PS2 Showcases</span>
            </div>
            <p class="load-glance-desc" style="margin-top:0.22rem">Optical Music &amp; DVD Video players, 3D Model &amp; Font Explorers, Arcade Shmup, VU0 physics &amp; <code>COV1</code> overlays.</p>
          </div>
          <div>
            <button type="button" id="btn-load-browse-advanced" class="export-btn mini-btn mini-btn-accent icon-btn">
              <i class="fa-solid fa-rocket"></i>
              <span>Browse Advanced (${advCnt})</span>
            </button>
          </div>
        </div>
      </div>
    </div>
  `;

  el.panelLoad.querySelector('#btn-load-open-example-modal').addEventListener('click', () => {
    openExamplesModal(null);
  });
  el.panelLoad.querySelector('#btn-load-browse-basic').addEventListener('click', () => {
    openExamplesModal('basic');
  });
  el.panelLoad.querySelector('#btn-load-browse-advanced').addEventListener('click', () => {
    openExamplesModal('advanced');
  });

  el.panelLoad.querySelector('#btn-load-upload-zip').addEventListener('click', () => {
    el.inpUploadZip.click();
  });

  const ghForm = el.panelLoad.querySelector('#load-github-form');
  const ghRepoInput = el.panelLoad.querySelector('#load-github-repo-input');
  const ghRefInput = el.panelLoad.querySelector('#load-github-ref-input');
  const ghTokToggle = el.panelLoad.querySelector('#btn-load-github-token-toggle');
  const ghTokRow = el.panelLoad.querySelector('#load-github-token-row');
  const ghTokInput = el.panelLoad.querySelector('#load-github-token-input');
  const ghErrBox = el.panelLoad.querySelector('#load-github-error');
  const ghSubmitBtn = el.panelLoad.querySelector('#btn-load-github-submit');
  const blankForm = el.panelLoad.querySelector('#load-blank-form');
  const blankInput = el.panelLoad.querySelector('#load-blank-name-input');

  el.panelLoad.querySelector('#btn-load-github-toggle').addEventListener('click', () => {
    blankForm.classList.add('hidden');
    ghErrBox.classList.add('hidden');
    ghForm.classList.toggle('hidden');
    if (!ghForm.classList.contains('hidden')) {
      if (!ghRepoInput.value && state.project && state.project.githubSource) {
        ghRepoInput.value = state.project.githubSource.fullName || '';
        ghRefInput.value = state.project.githubSource.ref || '';
      }
      ghRepoInput.focus();
      ghRepoInput.select();
    }
  });

  ghTokToggle.addEventListener('click', () => {
    ghTokRow.classList.toggle('hidden');
    if (!ghTokRow.classList.contains('hidden')) {
      ghTokInput.focus();
    }
  });

  ghTokInput.addEventListener('change', () => {
    saveGitHubToken(ghTokInput.value);
    ghTokToggle.classList.toggle('active', Boolean(ghTokInput.value.trim()));
  });

  el.panelLoad.querySelector('#load-github-cancel').addEventListener('click', () => {
    ghForm.classList.add('hidden');
    ghErrBox.classList.add('hidden');
  });

  ghForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const spec = (ghRepoInput.value || '').trim();
    const ref = (ghRefInput.value || '').trim();
    const tok = (ghTokInput.value || '').trim();
    saveGitHubToken(tok);
    ghTokToggle.classList.toggle('active', Boolean(tok));
    ghErrBox.classList.add('hidden');
    ghSubmitBtn.disabled = true;
    try {
      const ok = await loadProjectFromGitHub(spec, { ref, token: tok });
      if (ok) {
        ghForm.classList.add('hidden');
      }
    } catch (err) {
      ghErrBox.textContent = err && err.message ? err.message : String(err);
      ghErrBox.classList.remove('hidden');
    } finally {
      if (ghSubmitBtn.isConnected) ghSubmitBtn.disabled = false;
    }
  });

  el.panelLoad.querySelector('#btn-load-new-blank').addEventListener('click', () => {
    ghForm.classList.add('hidden');
    blankForm.classList.toggle('hidden');
    if (!blankForm.classList.contains('hidden')) {
      blankInput.focus();
      blankInput.select();
    }
  });
  el.panelLoad.querySelector('#load-blank-cancel').addEventListener('click', () => {
    blankForm.classList.add('hidden');
  });
  blankForm.addEventListener('submit', async (e) => {
    e.preventDefault();
    const title = (blankInput.value || 'My PlayStation 2 Game').trim() || 'My PlayStation 2 Game';
    blankForm.classList.add('hidden');
    await loadNewBlankWorkspace(title);
  });

  renderLoadTabExamples();
}

function renderLoadTabExamples() {
  if (!el.panelLoad) return;
  const activeGhBar = el.panelLoad.querySelector('#load-github-active-bar');
  const currentCard = el.panelLoad.querySelector('#load-current-workspace-card');

  if (currentCard) {
    const proj = state.project;
    if (proj) {
      const activeEx = proj.exampleId ? CITRINE_EXAMPLES.find((e) => e.id === proj.exampleId) : null;
      const srcCnt = Object.keys(proj.textFiles || {}).length;
      const binCnt = Object.keys(proj.binaryFiles || {}).length;
      const catBadge = activeEx
        ? `${activeEx.category === 'basic' ? 'Basic' : 'Advanced'} • ${activeEx.tier}`
        : proj.githubSource
          ? 'GitHub Repository'
          : proj.localDiskMounted
            ? 'Local Disk Workspace'
            : 'Custom Workspace';
      currentCard.innerHTML = `
        <div class="load-current-meta">
          <div class="load-current-title-row">
            <strong>Active: ${escHtml(proj.name)}</strong>
            <span class="wb-badge">${escHtml(catBadge)}</span>
          </div>
          <span class="wb-meta">${srcCnt} source/text file(s) • ${binCnt} binary asset(s) • Entry: <code>${escHtml(proj.entry || 'main.cr')}</code></span>
        </div>
        <div class="subtab-bar-group">
          ${
            activeEx
              ? `<button type="button" id="btn-load-reload-active-ex" class="export-btn mini-btn icon-btn" title="Reset &amp; reload a clean copy of ${escHtml(activeEx.title)}"><i class="fa-solid fa-rotate-right"></i><span>Reset Example</span></button>`
              : ''
          }
        </div>
      `;
      const relBtn = currentCard.querySelector('#btn-load-reload-active-ex');
      if (relBtn && activeEx) {
        relBtn.addEventListener('click', async () => {
          await loadExampleIntoWorkspace(activeEx.id);
        });
      }
    } else {
      currentCard.innerHTML = '<span class="wb-meta">Initializing workspace…</span>';
    }
  }

  if (activeGhBar) {
    const gh = state.project && state.project.githubSource;
    if (gh) {
      const subTxt = gh.subdir ? `/${gh.subdir}` : '';
      const statsTxt = `${gh.sourceCount || 0} source • ${gh.assetCount || 0} assets (${formatBytes(gh.assetBytes || 0)})`;
      activeGhBar.innerHTML = `
        <div class="load-github-active-info">
          <i class="fa-brands fa-github"></i>
          <strong>${escHtml(gh.fullName)}${escHtml(subTxt)}</strong>
          <span class="wb-badge">@${escHtml(gh.ref || 'main')}</span>
          <span class="wb-meta">${escHtml(statsTxt)}</span>
        </div>
        <div class="subtab-bar-group">
          <a href="${escHtml(gh.htmlUrl || `https://github.com/${gh.fullName}`)}" target="_blank" rel="noopener" class="export-btn mini-btn icon-btn" title="View repository on GitHub">
            <i class="fa-solid fa-arrow-up-right-from-square"></i>
            <span>GitHub</span>
          </a>
          <button type="button" id="btn-load-github-repull" class="export-btn mini-btn mini-btn-accent icon-btn" title="Re-pull latest commits &amp; assets from ${escHtml(gh.fullName)}@${escHtml(gh.ref || 'main')}">
            <i class="fa-solid fa-arrows-rotate"></i>
            <span>Re-pull</span>
          </button>
        </div>
      `;
      activeGhBar.classList.remove('hidden');
      const repullBtn = activeGhBar.querySelector('#btn-load-github-repull');
      if (repullBtn) {
        repullBtn.addEventListener('click', async () => {
          repullBtn.disabled = true;
          try {
            const spec = gh.subdir
              ? `https://github.com/${gh.fullName}/tree/${gh.ref}/${gh.subdir}`
              : gh.fullName;
            await loadProjectFromGitHub(spec, { ref: gh.ref });
          } catch (err) {
            setStatusBadge('error', (err && err.message) || 'GitHub re-pull failed');
          } finally {
            if (repullBtn.isConnected) repullBtn.disabled = false;
          }
        });
      }
    } else {
      activeGhBar.classList.add('hidden');
      activeGhBar.innerHTML = '';
    }
  }

  if (el.examplesModal && !el.examplesModal.classList.contains('hidden')) {
    renderExamplesModal();
  }
}

// -----------------------------------------------------------------------------
// 9. Single-Workspace Lifecycle, Hydration & Left File Tabs
// -----------------------------------------------------------------------------
function scheduleAutosave() {
  if (!state.project) return;
  clearTimeout(autosaveTimer);
  autosaveTimer = setTimeout(() => {
    saveProjectRecord(state.project).catch(() => {});
  }, 320);
}

async function getProjectFileBytes(relPath) {
  if (!state.project) return new Uint8Array(0);
  if (state.project.textFiles[relPath] !== undefined) {
    return new TextEncoder().encode(state.project.textFiles[relPath]);
  }
  const bin = await readBinaryAsset(state.project.id, relPath);
  if (bin) return bin;
  const meta = state.project.binaryFiles[relPath];
  if (meta && meta.url) {
    const bytes = await fetchLazyBinaryBytes(meta, getSavedGitHubToken());
    if (bytes) {
      await writeBinaryAsset(state.project.id, relPath, bytes);
      return bytes;
    }
  }
  return new Uint8Array(0);
}

async function materializeFullWorkspaceMap() {
  showProgress('Hydrating workspace assets…', 30, 'OPFS');
  const hydratedBins = await hydrateLazyBinaryAssets(
    state.project,
    (txt, pct) => {
      showProgress(txt, pct, 'Lazy Media');
    },
    { authToken: getSavedGitHubToken() }
  );
  return Object.assign({}, hydratedBins, state.project.textFiles);
}

function projectNeedsBinaryHydrationForCompile(proj) {
  if (!proj || !proj.textFiles) return false;
  if (proj.binaryFiles) {
    for (const bpath of Object.keys(proj.binaryFiles)) {
      if (/\.(?:a|o)$/i.test(bpath)) return true;
    }
  }
  for (const [path, src] of Object.entries(proj.textFiles)) {
    if (!path.endsWith('.cr') || typeof src !== 'string') continue;
    if (/\{\{[\s\S]*?\b(?:run|read_file)\s*\(/.test(src)) {
      return true;
    }
  }
  return false;
}

function buildDefaultDiscConfig() {
  return {
    mediaType: state.settings.defaultMedia || 'auto',
    loose: !state.settings.packPak,
    release: Boolean(state.settings.releaseMode),
  };
}

function createProjectFromExample(ex) {
  const binaryFiles = {};
  for (const b of ex.binaryAssets || []) {
    binaryFiles[b.path] = { size: b.size, url: b.url, sha: b.sha };
  }
  return {
    id: WORKSPACE_ID,
    name: ex.title,
    entry: ex.entry || 'main.cr',
    exampleId: ex.id,
    mountedExtras: false,
    discConfig: buildDefaultDiscConfig(),
    textFiles: Object.assign({}, ex.files),
    binaryFiles,
  };
}

async function loadExampleIntoWorkspace(exampleId) {
  const ex = CITRINE_EXAMPLES.find((e) => e.id === exampleId);
  if (!ex) return false;
  await deleteProjectRecord(WORKSPACE_ID);
  const proj = createProjectFromExample(ex);
  await activateProject(proj);
  setStatusBadge('ready', `Loaded ${ex.title}`);
  return true;
}

async function loadNewBlankWorkspace(rawTitle) {
  const cleanTitle = String(rawTitle || 'My PlayStation 2 Game').trim() || 'My PlayStation 2 Game';
  const safeStr = cleanTitle.replace(/"/g, '');
  const starterCode = [
    `# ${safeStr}`,
    '# DualShock 2 / Keyboard starter template running at 60 FPS on PlayStation 2.',
    'require "citrine"',
    '',
    `Citrine.init_window(640, 448, "${safeStr}")`,
    'Citrine.set_target_fps(60)',
    '',
    'px = 320',
    'py = 240',
    'frame = 0',
    '',
    'while Citrine.window_open?',
    '  frame += 1',
    '  px -= 4 if Citrine.button_down?(0, Citrine::Button::LEFT)',
    '  px += 4 if Citrine.button_down?(0, Citrine::Button::RIGHT)',
    '  py -= 4 if Citrine.button_down?(0, Citrine::Button::UP)',
    '  py += 4 if Citrine.button_down?(0, Citrine::Button::DOWN)',
    '  px = px.clamp(24, 616)',
    '  py = py.clamp(24, 424)',
    '',
    '  Citrine.begin_drawing',
    '  Citrine.clear_background(Citrine::Color.new(18_u8, 20_u8, 30_u8, 255_u8))',
    `  Citrine.draw_text("${safeStr} // PlayStation 2", 40, 40, 20, Citrine::Color::WHITE)`,
    '  Citrine.draw_text("D-Pad: Move  |  60 FPS GS Hardware Rasterizer", 40, 68, 12, Citrine::Color::LIGHT_GRAY)',
    '  Citrine.draw_circle(px + (Math.cos(frame * 0.05) * 48).to_i, py, 24, Citrine::Color::GOLD)',
    '  Citrine.end_drawing',
    'end',
    '',
    'Citrine.close_window',
    '',
  ].join('\n');

  await deleteProjectRecord(WORKSPACE_ID);
  await activateProject({
    id: WORKSPACE_ID,
    name: cleanTitle,
    entry: 'main.cr',
    exampleId: null,
    mountedExtras: false,
    discConfig: buildDefaultDiscConfig(),
    textFiles: { 'main.cr': starterCode },
    binaryFiles: {},
  });
  switchRightPanel('files');
  setStatusBadge('ready', `Created ${cleanTitle}`);
}

async function loadProjectFromZipFile(zipFile) {
  if (!zipFile) return;
  showProgress(`Extracting ${zipFile.name}…`, 45, 'Project ZIP');
  try {
    const zipBytes = new Uint8Array(await zipFile.arrayBuffer());
    const entries = await extractZipArchive(zipBytes);
    if (!entries || entries.length === 0) {
      setStatusBadge('error', 'Empty .ZIP archive');
      return;
    }

    await deleteProjectRecord(WORKSPACE_ID);
    const textFiles = {};
    const binaryFiles = {};
    const dec = new TextDecoder('utf-8');

    for (const ent of entries) {
      if (isTextPath(ent.name) && ent.data.byteLength < 512 * 1024) {
        textFiles[ent.name] = dec.decode(ent.data);
      } else {
        await writeBinaryAsset(WORKSPACE_ID, ent.name, ent.data);
        binaryFiles[ent.name] = { size: ent.data.byteLength };
      }
    }

    const crFiles = Object.keys(textFiles).filter((p) => p.endsWith('.cr')).sort();
    const entry =
      textFiles['main.cr'] !== undefined
        ? 'main.cr'
        : crFiles.find((p) => !p.startsWith('tools/')) || crFiles[0] || 'main.cr';
    if (Object.keys(textFiles).length === 0) {
      textFiles['main.cr'] = 'require "citrine"\n';
    }

    const projName = zipFile.name.replace(/\.zip$/i, '') || 'Imported PS2 Project';
    await activateProject({
      id: WORKSPACE_ID,
      name: projName,
      entry,
      exampleId: null,
      mountedExtras: false,
      discConfig: buildDefaultDiscConfig(),
      textFiles,
      binaryFiles,
    });
    switchRightPanel('files');
    setStatusBadge('ready', `Loaded ${projName} (${entries.length} files)`);
  } catch (err) {
    setStatusBadge('error', 'Invalid Project .ZIP');
    console.error('[CitrineStudio] ZIP load error:', err);
  } finally {
    hideProgress();
  }
}

async function loadProjectFromGitHub(rawSpec, options = {}) {
  if (state.busy) throw new Error('Toolchain is currently busy — wait for the active build to finish.');
  state.busy = true;
  setStatusBadge('running', 'Pulling GitHub repository…');
  showProgress('Connecting to GitHub API…', 10, 'GitHub');
  appendCompilerLogLine('stage', `Pulling GitHub repository: ${rawSpec}`, 'GitHub Loader');

  try {
    const pulled = await pullGitHubRepository(rawSpec, {
      ref: options.ref || '',
      token: options.token !== undefined ? options.token : getSavedGitHubToken(),
      onProgress: (txt, pct) => {
        showProgress(txt, pct, 'GitHub');
        setStatusBadge('running', txt);
      },
    });

    await deleteProjectRecord(WORKSPACE_ID);
    await activateProject({
      id: WORKSPACE_ID,
      name: pulled.name,
      entry: pulled.entry,
      exampleId: null,
      mountedExtras: false,
      githubSource: pulled.githubSource,
      discConfig: buildDefaultDiscConfig(),
      textFiles: pulled.textFiles,
      binaryFiles: pulled.binaryFiles,
    });

    const gh = pulled.githubSource;
    const msg = `Pulled ${gh.fullName}@${gh.ref} (${gh.sourceCount} source, ${gh.assetCount} assets)`;
    appendCompilerLogLine('success', msg, 'GitHub Ready');
    xterm.writeln(`\r\n\x1b[32m[GitHub]\x1b[0m ${msg}\r\n`);
    switchRightPanel('files');
    setStatusBadge('ready', `Pulled ${gh.fullName}`);
    return true;
  } catch (err) {
    const errMsg = err && err.message ? err.message : String(err);
    appendCompilerLogLine('error', `GitHub pull failed: ${errMsg}`, 'GitHub Error');
    setStatusBadge('error', 'GitHub Pull Failed');
    throw err;
  } finally {
    state.busy = false;
    hideProgress();
  }
}

async function activateProject(proj) {
  proj.id = proj.localDiskMounted ? proj.id : WORKSPACE_ID;
  if (!proj.discConfig) proj.discConfig = buildDefaultDiscConfig();

  state.project = proj;
  state.lastIsoResult = null;
  state.collapsedFolders.clear();
  if (Object.keys(proj.textFiles || {}).some((k) => k.startsWith('lib/'))) {
    state.collapsedFolders.add('lib');
  }
  state.filesInlinePrompt = null;
  inspectorCtrl.setCompileReport(null);
  isoStudioCtrl.setBuildReport(null);
  isoStudioCtrl.render();

  await saveProjectRecord(proj);

  el.projectTitleBanner.textContent = proj.name;
  el.entryIndicator.textContent = `Entry: ${proj.entry || 'main.cr'}`;

  if (el.btnSaveLocal) {
    el.btnSaveLocal.classList.toggle('hidden', !proj.localDiskMounted);
  }

  const entryName = proj.entry || 'main.cr';
  const codeKeys = listSourceCodeFiles();
  const nonShardKeys = codeKeys.filter((k) => !k.startsWith('lib/'));
  const initialKeys = nonShardKeys.length > 0 ? nonShardKeys : codeKeys;
  const orderedTabs =
    initialKeys.includes(entryName)
      ? [entryName, ...initialKeys.filter((k) => k !== entryName)]
      : initialKeys;
  state.openTabs = orderedTabs.slice(0, 6);
  const firstTab = state.openTabs[0] || entryName;

  if (proj.textFiles[firstTab] !== undefined) {
    state.activeFile = firstTab;
    setEditorDocument(firstTab, proj.textFiles[firstTab]);
  }
  renderFileTabs();
  renderFilesTreeTab();
  assetsCtrl.resetSelection();
  renderLoadTabExamples();

  if (state.studioReady) {
    docsCtrl.refreshGameDocs(false);
  }
}

async function mountOptionalExampleAssets() {
  const proj = state.project;
  if (!proj || !proj.exampleId) return;
  const ex = CITRINE_EXAMPLES.find((e) => e.id === proj.exampleId);
  if (!ex || !ex.optionalAssets) return;

  for (const asset of ex.optionalAssets) {
    proj.binaryFiles[asset.path] = { size: asset.size, url: asset.url, sha: asset.sha };
  }

  if (ex.id === 'advanced/03_multi_format_model_viewer' && proj.textFiles['main.cr']) {
    const extraLines = [
      'add_model "models_src/obj/sword_shield_gold.obj", "Royal Sword & Shield", "Weapons & Gear", "KayKit • CC0"',
      'add_model "models_src/fbx/barrel_large_decorated.fbx", "Ironbound Oak Barrel", "Dungeon Props", "KayKit • CC0"',
      'add_model "models_src/dae/stallRed.dae", "Merchant Market Stall", "Architecture", "Kenney • CC0"',
      'add_model "models_src/stl/fountainRound.stl", "Town Plaza Fountain", "Monuments", "Kenney • CC0"',
    ].join('\n');
    proj.textFiles['main.cr'] = proj.textFiles['main.cr'].replace(
      'build_model_disc!',
      `${extraLines}\nbuild_model_disc!`
    );
    if (state.activeFile === 'main.cr') setEditorDocument('main.cr', proj.textFiles['main.cr']);
  } else if (ex.id === 'advanced/04_pan_unicode_font_explorer' && proj.textFiles['main.cr']) {
    const extraFonts = [
      'add_font "fonts_src/AvenuePixel-Regular.otf", "Avenue Pixel", "PostScript CFF (.otf)", "OFL-1.1"',
      'add_font "fonts_src/Abstractus.woff", "Abstractus", "WOFF 1.0 WebFonts", "OFL-1.1"',
      'add_font "fonts_src/citrine_term_6x10.bdf", "Citrine Terminal 6x10", "X11 BDF Bitmap (.bdf)", "CC0-1.0"',
      'add_font "assets/fonts/VonwaonBitmap-16px.ttf", "VonwaonBitmap 16px CJK", "Pan-Unicode CJK (.ttf)", "CC0-1.0"',
    ].join('\n');
    proj.textFiles['main.cr'] = proj.textFiles['main.cr'].replace(
      'build_font_disc!',
      `${extraFonts}\nbuild_font_disc!`
    );
    if (state.activeFile === 'main.cr') setEditorDocument('main.cr', proj.textFiles['main.cr']);
  }

  proj.mountedExtras = true;
  await hydrateLazyBinaryAssets(proj, (txt, pct) => showProgress(txt, pct, 'Extra Pack'));
  hideProgress();
  await saveProjectRecord(proj);
  assetsCtrl.refreshAssetList(true);
  setStatusBadge('ready', `Mounted ${ex.optionalAssets.length} extra assets!`);
}

function renderFileTabs() {
  if (!state.project) return;
  // Strictly guarantee ONLY Crystal & text files appear in Left Editor tabs!
  state.openTabs = state.openTabs.filter((p) => state.project.textFiles[p] !== undefined && isCodeEditorFile(p));
  if (state.openTabs.length === 0 && state.project.textFiles[state.project.entry] !== undefined) {
    state.openTabs = [state.project.entry];
  }

  el.fileTabs.innerHTML = state.openTabs
    .map((path) => {
      const active = path === state.activeFile ? 'active' : '';
      const base = path.includes('/') ? path.slice(path.lastIndexOf('/') + 1) : path;
      const iconCls = getSourceFileIconClass(path);
      const closeBtn =
        path !== state.project.entry
          ? `<span class="file-tab-close" data-close-tab="${escHtml(path)}" title="Close tab">×</span>`
          : '';
      return `<button type="button" class="file-tab ${active}" data-open-tab="${escHtml(path)}" title="${escHtml(path)}"><i class="${iconCls}" style="margin-right:0.25rem;opacity:0.8"></i>${escHtml(base)} ${closeBtn}</button>`;
    })
    .join('');

  el.fileTabs.querySelectorAll('[data-open-tab]').forEach((btn) => {
    btn.addEventListener('click', (e) => {
      const closeTarget = e.target.closest('[data-close-tab]');
      if (closeTarget) {
        e.stopPropagation();
        const target = closeTarget.dataset.closeTab;
        state.openTabs = state.openTabs.filter((t) => t !== target);
        if (state.activeFile === target) {
          openFileInStudio(state.openTabs[0] || state.project.entry);
        } else {
          renderFileTabs();
        }
        return;
      }
      openFileInStudio(btn.dataset.openTab);
    });
  });
}

async function openFileInStudio(relPath) {
  if (!state.project || !relPath) return;

  // Source / Text Editor file -> open in Left CodeMirror Editor
  if (state.project.textFiles[relPath] !== undefined && isCodeEditorFile(relPath)) {
    state.activeFile = relPath;
    if (!state.openTabs.includes(relPath)) state.openTabs.push(relPath);
    setEditorDocument(relPath, state.project.textFiles[relPath]);
    renderFileTabs();
    renderFilesTreeTab();
    return;
  }

  // Game Asset (binary OR text-encoded asset format like .obj/.gltf/.bdf/.fnt) -> open in `Assets` tab!
  switchRightPanel('assets');
  await assetsCtrl.openAsset(relPath);
}

async function removeFileFromProject(relPath) {
  if (!state.project || relPath === state.project.entry) return;
  const wasCode = state.project.textFiles[relPath] !== undefined && isCodeEditorFile(relPath);
  delete state.project.textFiles[relPath];
  if (state.project.binaryFiles[relPath]) {
    delete state.project.binaryFiles[relPath];
    await deleteBinaryAsset(state.project.id, relPath);
  }
  state.openTabs = state.openTabs.filter((t) => t !== relPath);
  await saveProjectRecord(state.project);

  if (wasCode) {
    if (state.activeFile === relPath) {
      await openFileInStudio(state.openTabs[0] || state.project.entry);
    } else {
      renderFileTabs();
      renderFilesTreeTab();
    }
  } else {
    assetsCtrl.refreshAssetList(false);
  }
}

async function ingestWorkerSnapshotChanges(snapshot) {
  if (!state.project) return;
  const dec = new TextDecoder('utf-8');
  for (const rel of Object.keys(snapshot)) {
    if (rel.startsWith('.citrine/cache/tool_manifest')) continue;
    const bytes = snapshot[rel];
    if (isCodeEditorFile(rel) && bytes.byteLength < 512 * 1024) {
      state.project.textFiles[rel] = dec.decode(bytes);
    } else {
      await writeBinaryAsset(state.project.id, rel, bytes);
      state.project.binaryFiles[rel] = { size: bytes.byteLength };
    }
  }
  await saveProjectRecord(state.project);
  renderFileTabs();
  renderFilesTreeTab();
  assetsCtrl.refreshAssetList(false);
}

// -----------------------------------------------------------------------------
// 10. Core Toolchain Actions: Format, Compile .ELF, Build .ISO & CLI
// -----------------------------------------------------------------------------
async function formatCurrentEditorFile() {
  if (!state.project || !state.activeFile.endsWith('.cr')) return;
  const src = editorView.state.doc.toString();
  const res = await callWorker('format', { source: src });
  if (res && res.ok) {
    applyCompileDiagnostic(null);
    setEditorDocument(state.activeFile, res.formatted);
    state.project.textFiles[state.activeFile] = res.formatted;
    scheduleAutosave();
    setStatusBadge('ready', `Formatted ${state.activeFile}`);
  } else if (res) {
    applyCompileDiagnostic(res);
    setStatusBadge('error', `Syntax error (Ln ${res.line})`);
  }
}

async function compileCurrentWorkspace(disasmSymbol = 'main', disasmCount = 96) {
  if (!state.project || state.busy) return;
  state.busy = true;
  const entry = state.project.entry || 'main.cr';
  startBuildOperation(`Compile BOOT.ELF (${entry})`);
  setStatusBadge('running', `Compiling ${entry} → BOOT.ELF…`);
  showProgress('Compiling Crystal → Citrine-32 .cbc → R5900 BOOT.ELF…', 45, 'Compiler');

  try {
    const files = projectNeedsBinaryHydrationForCompile(state.project)
      ? await materializeFullWorkspaceMap()
      : Object.assign({}, state.project.textFiles);
    const res = await callWorker('compile', {
      files,
      clean: true,
      entry,
      release: Boolean(state.project.discConfig && state.project.discConfig.release),
      disasmSymbol,
      disasmCount,
      includeElfBytes: true,
    });

    if (!res || !res.ok) {
      const errMsg = (res && res.error) || 'Compilation failed';
      await applyCompileDiagnostic(res);
      finishBuildOperation(false, errMsg);
      setStatusBadge('error', 'Compile Error');
      xterm.writeln(`\r\n\x1b[31m[Compile Error] ${errMsg}\x1b[0m`);
      return;
    }

    applyCompileDiagnostic(null);
    inspectorCtrl.setCompileReport(res);
    switchRightPanel('compile');
    finishBuildOperation(true, `BOOT.ELF ready (${formatBytes(res.elf_bytes)}, ${res.elapsed_ms} ms)`);
    setStatusBadge('ready', `BOOT.ELF ready (${res.elapsed_ms} ms)`);
  } finally {
    state.busy = false;
    hideProgress();
  }
}

async function buildAndDownloadIso(autoDownload = true, staySilentSwitch = false) {
  if (!state.project || state.busy) return null;
  state.busy = true;
  const entry = state.project.entry || 'main.cr';
  startBuildOperation(`Build PlayStation 2 .ISO (${state.project.name})`);
  setStatusBadge('running', 'Mastering PlayStation 2 .ISO…');
  showProgress('Compiling BOOT.ELF, packing CPA1 .PAK & mastering ISO9660/UDF…', 55, 'ISO Studio');

  try {
    const files = await materializeFullWorkspaceMap();
    const cfg = state.project.discConfig || {};
    const res = await callWorker('build-iso', {
      projectId: state.project.id,
      files,
      clean: true,
      entry,
      release: Boolean(cfg.release),
      loose: Boolean(cfg.loose),
      mediaType: cfg.mediaType || 'auto',
    });

    if (!res || !res.ok) {
      const errMsg = (res && res.error) || 'ISO build failed';
      await applyCompileDiagnostic(res);
      finishBuildOperation(false, errMsg);
      setStatusBadge('error', 'ISO Build Failed');
      xterm.writeln(`\r\n\x1b[31m[ISO Build Error] ${errMsg}\x1b[0m`);
      return null;
    }

    applyCompileDiagnostic(null);
    state.lastIsoResult = res;
    isoStudioCtrl.setBuildReport(res);
    if (!staySilentSwitch) {
      switchRightPanel('iso');
    }
    const summary = `${res.media_type} .ISO (${formatBytes(res.iso_bytes)}, ${res.total_sectors} sectors)`;
    finishBuildOperation(true, summary);
    setStatusBadge('ready', `Built .ISO (${formatBytes(res.iso_bytes)})`);
    xterm.writeln(
      `\r\n\x1b[32m[ISO Ready]\x1b[0m ${res.media_type} — ${formatBytes(res.iso_bytes)} (${res.total_sectors} sectors, ${res.elapsed_ms} ms)\r\n`
    );

    if (autoDownload) {
      await downloadBuiltIsoNow();
    }
    return res;
  } finally {
    state.busy = false;
    hideProgress();
  }
}

async function resolveBuiltIsoFileOrBlob(res) {
  if (!res || !res.ok) return null;
  if (res.opfsIsoName) {
    const opfsFile = await getOpfsBuildIsoFile(res.opfsIsoName);
    if (opfsFile) return opfsFile;
  }
  if (res.isoBytes) {
    return new Blob([res.isoBytes], { type: 'application/octet-stream' });
  }
  return null;
}

async function buildAndPlayIso() {
  if (!state.project || state.busy) return false;
  const res = await buildAndDownloadIso(false, true);
  if (!res || !res.ok) return false;
  const isoFile = await resolveBuiltIsoFileOrBlob(res);
  if (!isoFile) {
    setStatusBadge('error', 'Built .ISO file unavailable');
    return false;
  }
  const cleanBase = (state.project.exampleId || state.project.name || 'citrine_ps2')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '_')
    .replace(/^_+|_+$/g, '');
  switchRightPanel('play');
  try {
    setStatusBadge('running', 'Booting PS2 Emulator…');
    const booted = await emulatorCtrl.bootIsoFile(isoFile, `${cleanBase || 'citrine_ps2'}.iso`);
    if (booted) setStatusBadge('ready', 'Running on PS2 (TabStationToo)');
    return booted;
  } catch (err) {
    setStatusBadge('error', (err && err.message) || 'Emulator boot failed');
    return false;
  }
}

async function playExistingOrBuildIso() {
  if (state.lastIsoResult && state.lastIsoResult.ok) {
    const isoFile = await resolveBuiltIsoFileOrBlob(state.lastIsoResult);
    if (isoFile) {
      const cleanBase = (state.project.exampleId || state.project.name || 'citrine_ps2')
        .toLowerCase()
        .replace(/[^a-z0-9_-]+/g, '_')
        .replace(/^_+|_+$/g, '');
      switchRightPanel('play');
      try {
        const booted = await emulatorCtrl.bootIsoFile(isoFile, `${cleanBase || 'citrine_ps2'}.iso`);
        if (booted) setStatusBadge('ready', 'Running on PS2 (TabStationToo)');
        return booted;
      } catch (err) {
        setStatusBadge('error', (err && err.message) || 'Emulator boot failed');
        return false;
      }
    }
  }
  return await buildAndPlayIso();
}

async function quickBootCompiledElf() {
  const rep = inspectorCtrl.lastReport;
  if (!rep || !rep.ok || !rep.elfBytes) {
    await compileCurrentWorkspace();
  }
  const readyRep = inspectorCtrl.lastReport;
  if (!readyRep || !readyRep.ok || !readyRep.elfBytes) return false;
  switchRightPanel('play');
  try {
    setStatusBadge('running', 'Booting BOOT.ELF on PS2…');
    const booted = await emulatorCtrl.bootElfBytes(readyRep.elfBytes, 'BOOT.ELF');
    if (booted) setStatusBadge('ready', 'Running BOOT.ELF on PS2');
    return booted;
  } catch (err) {
    setStatusBadge('error', (err && err.message) || 'ELF boot failed');
    return false;
  }
}

async function downloadBuiltIsoNow() {
  const res = state.lastIsoResult;
  if (!res || !res.ok) return;
  const cleanBase = (state.project.exampleId || state.project.name || 'citrine_ps2')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '_')
    .replace(/^_+|_+$/g, '');
  const fileName = `${cleanBase || 'citrine_ps2'}.iso`;

  if (res.opfsIsoName) {
    const opfsFile = await getOpfsBuildIsoFile(res.opfsIsoName);
    if (opfsFile) {
      await triggerDownloadFileOrBlob(opfsFile, fileName);
      return;
    }
  }
  if (res.isoBytes) {
    await triggerDownloadFileOrBlob(new Blob([res.isoBytes], { type: 'application/octet-stream' }), fileName);
  }
}

async function runCitrineCliCommand(rawCmdLine) {
  if (!state.project || state.cliRunning) return;
  const trimmed = String(rawCmdLine || '').trim().replace(/^citrine\s+/i, '');
  if (!trimmed) return;

  const args = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m;
  while ((m = re.exec(trimmed)) !== null) {
    args.push(m[1] !== undefined ? m[1] : m[2] !== undefined ? m[2] : m[3]);
  }

  switchRightPanel('terminal');
  xterm.writeln(`\r\n\x1b[1m$ citrine ${args.join(' ')}\x1b[0m`);
  state.cliRunning = true;
  setStatusBadge('running', `citrine ${args[0] || ''}`);

  if (ptyCtrl) {
    Atomics.store(ptyCtrl, PTY_WRITE_HEAD, 0);
    Atomics.store(ptyCtrl, PTY_READ_TAIL, 0);
    Atomics.store(ptyCtrl, PTY_RAW_MODE, 0);
    Atomics.store(ptyCtrl, PTY_ECHO_MODE, 1);
    Atomics.store(ptyCtrl, PTY_EOF_FLAG, 0);
    Atomics.store(ptyCtrl, PTY_INTR_FLAG, 0);
    Atomics.store(ptyCtrl, PTY_COLS, xterm.cols || 80);
    Atomics.store(ptyCtrl, PTY_ROWS, xterm.rows || 24);
  }

  const files = await materializeFullWorkspaceMap();
  hideProgress();
  await callWorker('run-cli', { args, files, ptySab });
}

// -----------------------------------------------------------------------------
// 11. Scoped Uploads (Source vs Assets vs Project .ZIP vs Drag-and-Drop)
// -----------------------------------------------------------------------------
async function importSourceFiles(fileList) {
  if (!state.project || !fileList || fileList.length === 0) return;
  let firstCode = '';
  const dec = new TextDecoder('utf-8');
  for (const file of fileList) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    const clean = file.name.replace(/\\/g, '/').replace(/^\/+/, '');
    if (isCodeEditorFile(clean)) {
      state.project.textFiles[clean] = dec.decode(bytes);
      if (!firstCode) firstCode = clean;
    } else {
      const target = `assets/${clean}`;
      await writeBinaryAsset(state.project.id, target, bytes);
      state.project.binaryFiles[target] = { size: bytes.byteLength };
    }
  }
  await saveProjectRecord(state.project);
  renderFilesTreeTab();
  assetsCtrl.refreshAssetList(false);
  if (firstCode) await openFileInStudio(firstCode);
  setStatusBadge('ready', `Uploaded ${fileList.length} source file(s)`);
}

async function importAssetFiles(fileList) {
  if (!state.project || !fileList || fileList.length === 0) return;
  let firstAsset = '';
  for (const file of fileList) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    const clean = file.name.replace(/\\/g, '/').replace(/^\/+/, '');
    const rel = clean.startsWith('assets/') ? clean : `assets/${clean}`;
    await writeBinaryAsset(state.project.id, rel, bytes);
    state.project.binaryFiles[rel] = { size: bytes.byteLength };
    if (!firstAsset) firstAsset = rel;
  }
  await saveProjectRecord(state.project);
  switchRightPanel('assets');
  assetsCtrl.refreshAssetList(false);
  if (firstAsset) await assetsCtrl.openAsset(firstAsset);
  setStatusBadge('ready', `Added ${fileList.length} game asset(s)`);
}

async function handleDroppedFiles(fileList) {
  if (!state.project || !fileList || fileList.length === 0) return;
  if (fileList.length === 1 && /\.(iso|pak)$/i.test(fileList[0].name)) {
    switchRightPanel('iso');
    await isoStudioCtrl.inspectExternalDiscOrPak(fileList[0]);
    return;
  }
  if (fileList.length === 1 && /\.zip$/i.test(fileList[0].name)) {
    await loadProjectFromZipFile(fileList[0]);
    return;
  }
  const srcFiles = [];
  const assetFiles = [];
  for (const f of fileList) {
    if (isCodeEditorFile(f.name)) srcFiles.push(f);
    else assetFiles.push(f);
  }
  if (srcFiles.length > 0) await importSourceFiles(srcFiles);
  if (assetFiles.length > 0) await importAssetFiles(assetFiles);
}

// -----------------------------------------------------------------------------
// 12. CC0-1.0 Public Domain Asset Library Modal (Triggered from `Assets` Tab)
// -----------------------------------------------------------------------------
function openCc0Modal() {
  renderCc0Modal();
  el.cc0Modal.classList.remove('hidden');
}

function renderCc0Modal() {
  const cats = [
    { id: 'ALL', label: 'All CC0' },
    { id: 'models', label: '3D Models' },
    { id: 'fonts', label: 'Fonts' },
    { id: 'textures', label: 'Textures' },
    { id: 'sfx', label: 'SFX' },
    { id: 'music', label: 'Music' },
    { id: 'video', label: 'Video' },
  ];
  el.cc0CatBar.innerHTML = cats
    .map(
      (c) =>
        `<button type="button" class="export-btn mini-btn ${state.cc0Category === c.id ? 'active' : ''}" data-cc0-cat="${c.id}">${c.label}</button>`
    )
    .join('');
  el.cc0CatBar.querySelectorAll('[data-cc0-cat]').forEach((b) => {
    b.addEventListener('click', () => {
      state.cc0Category = b.dataset.cc0Cat;
      renderCc0Modal();
    });
  });

  const q = state.cc0Query.trim().toLowerCase();
  const list = CITRINE_CC0_LIBRARY.filter((it) => {
    if (state.cc0Category !== 'ALL' && it.category !== state.cc0Category) return false;
    if (!q) return true;
    return (
      it.title.toLowerCase().includes(q) ||
      it.format.toLowerCase().includes(q) ||
      it.author.toLowerCase().includes(q) ||
      it.pack.toLowerCase().includes(q) ||
      it.filename.toLowerCase().includes(q)
    );
  });

  el.cc0Grid.innerHTML = list
    .map(
      (it) => `
      <div class="cc0-card">
        <div>
          <div class="cc0-card-head">
            <span>${escHtml(it.title)}</span>
            <span class="cc0-license-pill">${escHtml(it.license)} • ${escHtml(it.format)}</span>
          </div>
          <div class="cc0-credit-box" style="margin-top:0.3rem">
            <div><strong>Author:</strong> ${escHtml(it.author)}</div>
            <div><strong>Pack:</strong> <a href="${escHtml(it.sourceUrl)}" target="_blank" rel="noopener">${escHtml(it.pack)}</a></div>
            <div><strong>File:</strong> <code>${escHtml(it.filename)}</code> (${formatBytes(it.sizeBytes)})</div>
          </div>
        </div>
        <div class="cc0-card-actions">
          <button type="button" class="export-btn mini-btn mini-btn-accent icon-btn" data-add-cc0="${escHtml(it.id)}"><i class="fa-solid fa-plus"></i> Add Asset</button>
          <button type="button" class="export-btn mini-btn icon-btn" data-copy-cc0="${escHtml(it.id)}"><i class="fa-regular fa-copy"></i> Snippet</button>
        </div>
      </div>`
    )
    .join('');

  el.cc0Grid.querySelectorAll('[data-copy-cc0]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const item = CITRINE_CC0_LIBRARY.find((x) => x.id === btn.dataset.copyCc0);
      if (item && item.snippet) {
        try {
          await navigator.clipboard.writeText(item.snippet);
          setStatusBadge('ready', 'Copied CC0 snippet!');
        } catch (_) {}
      }
    });
  });

  el.cc0Grid.querySelectorAll('[data-add-cc0]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const item = CITRINE_CC0_LIBRARY.find((x) => x.id === btn.dataset.addCc0);
      if (!item || !state.project) return;
      btn.disabled = true;
      btn.textContent = 'Importing…';
      try {
        const targetRel = `${item.targetDir}/${item.filename}`;
        const resp = await fetch(item.url, { credentials: 'same-origin' });
        if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching ${item.url}`);
        const bytes = new Uint8Array(await resp.arrayBuffer());

        await writeBinaryAsset(state.project.id, targetRel, bytes);
        state.project.binaryFiles[targetRel] = { size: bytes.byteLength, url: item.url };

        for (const comp of item.companions || []) {
          const compRel = `${item.targetDir}/${comp.filename}`;
          const cr = await fetch(comp.url, { credentials: 'same-origin' });
          if (cr.ok) {
            const cb = new Uint8Array(await cr.arrayBuffer());
            await writeBinaryAsset(state.project.id, compRel, cb);
            state.project.binaryFiles[compRel] = { size: cb.byteLength, url: comp.url };
          }
        }

        // Record original author credit in `CREDITS.txt` (code/text file -> visible in Files & Left Editor)
        appendCc0Attribution(state.project.textFiles, item, targetRel);
        if (!state.openTabs.includes('CREDITS.txt')) state.openTabs.push('CREDITS.txt');

        await saveProjectRecord(state.project);
        renderFileTabs();
        renderFilesTreeTab();
        el.cc0Modal.classList.add('hidden');
        setStatusBadge('ready', `Added ${item.filename} + CREDITS.txt`);
        switchRightPanel('assets');
        assetsCtrl.refreshAssetList(false);
        await assetsCtrl.openAsset(targetRel);
      } catch (err) {
        setStatusBadge('error', 'CC0 Import Error');
        console.error(err);
      } finally {
        btn.disabled = false;
        btn.innerHTML = '<i class="fa-solid fa-plus"></i> Add Asset';
      }
    });
  });
}

// -----------------------------------------------------------------------------
// 13. Settings Menu & Clean Reset
// -----------------------------------------------------------------------------
function persistSettings() {
  try {
    localStorage.setItem(SETTINGS_STORAGE_KEY, JSON.stringify(state.settings));
  } catch (_) {}
}

function syncSettingsControlsFromState() {
  if (el.setFontSize) el.setFontSize.value = String(state.settings.fontSize || 13);
  if (el.setSyntaxMode) el.setSyntaxMode.value = state.settings.syntaxMode || 'auto';
  if (el.setWordWrap) el.setWordWrap.checked = Boolean(state.settings.wordWrap);
  if (el.setReleaseMode) el.setReleaseMode.checked = Boolean(state.settings.releaseMode);
  if (el.setDefaultMedia) el.setDefaultMedia.value = state.settings.defaultMedia || 'auto';
  if (el.setPackPak) el.setPackPak.checked = Boolean(state.settings.packPak);
  if (el.setAutoLogModal) el.setAutoLogModal.checked = Boolean(state.settings.autoOpenLogs);
}

function disarmCleanResetButton() {
  clearTimeout(state.cleanResetTimer);
  state.cleanResetArmed = false;
  if (el.btnCleanReset) el.btnCleanReset.classList.remove('confirming');
  if (el.btnCleanResetLabel) el.btnCleanResetLabel.textContent = 'Clean Reset';
}

async function performCleanResetAndReload() {
  window.__citrineResetting = true;
  state.wasmReady = false;
  state.uiBooted = false;
  state.studioReady = false;
  clearTimeout(autosaveTimer);
  disarmCleanResetButton();
  if (el.btnCleanReset) el.btnCleanReset.disabled = true;
  if (el.btnCleanResetLabel) el.btnCleanResetLabel.textContent = 'Resetting…';
  setStatusBadge('running', 'Resetting Citrine Studio…');
  try {
    studioWorker.terminate();
  } catch (_) {}
  if (macroToolWorker) {
    try {
      macroToolWorker.terminate();
    } catch (_) {}
    macroToolWorker = null;
  }
  await cleanResetAllBrowserStorage();
  location.reload();
}

// -----------------------------------------------------------------------------
// 14. UI Event Wiring & Boot
// -----------------------------------------------------------------------------
function wireUiEvents() {
  if (window.PaletteEngine) {
    window.PaletteEngine.initDom();
    const syncPalette = (ev) => {
      const pe = window.PaletteEngine;
      const pal = (ev && ev.detail && ev.detail.palette) || (pe && pe.currentPalette) || null;
      const cols =
        (ev && ev.detail && ev.detail.colors) ||
        (pe && pal ? pe.getResolvedColors(pal) : {});
      xterm.options.theme = buildXtermTheme(cols);
      refreshEditorSyntaxPalette(pal, cols);
    };
    document.addEventListener('palettechange', syncPalette);
    syncPalette();
    if (el.btnPaletteCatalog) {
      el.btnPaletteCatalog.addEventListener('click', () => {
        el.settingsModal.classList.add('hidden');
        window.PaletteEngine.openPaletteModal();
      });
    }
  }

  // Clicking project banner pill jumps straight to the `Load` tab
  if (el.activeProjectPill) {
    el.activeProjectPill.addEventListener('click', () => switchRightPanel('load'));
  }

  // Right-pane tab clicks + double-click Focus Mode
  el.panelTabs.querySelectorAll('.panel-tab').forEach((btn) => {
    btn.addEventListener('click', () => switchRightPanel(btn.dataset.panel));
    btn.addEventListener('dblclick', () => {
      switchRightPanel(btn.dataset.panel);
      setFocusMode(state.focusMode === 'right' ? 'none' : 'right');
    });
  });

  // Focus Mode buttons (Left Editor, Right Window Header & Delegated `[data-focus-tab]` in every tab)
  el.btnFocusEditor.addEventListener('click', () => {
    setFocusMode(state.focusMode === 'editor' ? 'none' : 'editor');
  });
  el.btnFocusOutput.addEventListener('click', () => {
    setFocusMode(state.focusMode === 'right' ? 'none' : 'right');
  });
  el.outputWindow.addEventListener('click', (e) => {
    const focusBtn = e.target.closest('[data-focus-tab]');
    if (!focusBtn) return;
    const tabName = focusBtn.dataset.focusTab;
    if (tabName && tabName !== state.activeRightPanel) {
      switchRightPanel(tabName);
    }
    setFocusMode(state.focusMode === 'right' ? 'none' : 'right');
  });

  // Primary Actions: Play PS2, Build .ISO, Export .ZIP, Format, Save Local
  if (el.btnPlayPs2) {
    el.btnPlayPs2.addEventListener('click', () => buildAndPlayIso());
  }
  el.btnBuildIso.addEventListener('click', () => buildAndDownloadIso(true));
  el.btnFormat.addEventListener('click', () => formatCurrentEditorFile());

  el.btnExportZip.addEventListener('click', async () => {
    if (!state.project) return;
    showProgress('Packaging project .ZIP…', 70, 'ZIP');
    try {
      const allFiles = await materializeFullWorkspaceMap();
      const zipBlob = await createProjectZipBlob(allFiles);
      const slug = (state.project.exampleId || state.project.name || 'citrine_project')
        .toLowerCase()
        .replace(/[^a-z0-9_-]+/g, '_');
      await triggerDownloadFileOrBlob(zipBlob, `${slug || 'citrine_project'}.zip`);
    } finally {
      hideProgress();
    }
  });

  if (el.btnSaveLocal) {
    el.btnSaveLocal.addEventListener('click', async () => {
      if (!state.project || !state.project.localDiskMounted) return;
      el.btnSaveLocal.disabled = true;
      if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = 'Saving…';
      try {
        const resp = await fetch('./api/local-project/save', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ textFiles: state.project.textFiles }),
        });
        const data = await resp.json();
        if (resp.ok && data && data.ok) {
          setStatusBadge('ready', `Saved ${data.written || 0} file(s) to disk`);
          if (el.btnSaveLocalLabel) {
            el.btnSaveLocalLabel.textContent = 'Saved!';
            setTimeout(() => {
              el.btnSaveLocalLabel.textContent = 'Save to Disk';
            }, 1600);
          }
        } else {
          setStatusBadge('error', (data && data.error) || 'Disk save failed');
          if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = 'Save to Disk';
        }
      } catch (_) {
        setStatusBadge('error', 'Disk save error');
        if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = 'Save to Disk';
      } finally {
        el.btnSaveLocal.disabled = false;
      }
    });
  }

  // Scoped Hidden File Inputs
  el.inpUploadSource.addEventListener('change', async () => {
    await importSourceFiles(el.inpUploadSource.files);
    el.inpUploadSource.value = '';
  });
  el.inpUploadAssets.addEventListener('change', async () => {
    await importAssetFiles(el.inpUploadAssets.files);
    el.inpUploadAssets.value = '';
  });
  el.inpUploadZip.addEventListener('change', async () => {
    const f = el.inpUploadZip.files && el.inpUploadZip.files[0];
    if (f) await loadProjectFromZipFile(f);
    el.inpUploadZip.value = '';
  });

  // Compiler Logs Modal
  el.btnCompilerLog.addEventListener('click', () => openCompilerLogModal());
  el.compilerLogClose.addEventListener('click', () => el.compilerLogModal.classList.add('hidden'));
  el.btnClearCompilerLog.addEventListener('click', () => {
    state.buildLogs = [];
    renderCompilerLogModalContents();
  });
  el.btnCopyCompilerLog.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(state.buildLogs.join('\n'));
      setStatusBadge('ready', 'Copied compiler logs!');
    } catch (_) {}
  });

  // Settings Modal & Clean Reset
  syncSettingsControlsFromState();
  el.btnSettings.addEventListener('click', () => {
    disarmCleanResetButton();
    syncSettingsControlsFromState();
    el.settingsModal.classList.remove('hidden');
  });
  el.settingsClose.addEventListener('click', () => {
    disarmCleanResetButton();
    el.settingsModal.classList.add('hidden');
  });

  el.setFontSize.addEventListener('change', () => {
    const px = parseInt(el.setFontSize.value, 10) || 13;
    state.settings.fontSize = px;
    editorView.dispatch({ effects: fontSizeCompartment.reconfigure(makeFontSizeExtension(px)) });
    persistSettings();
  });

  if (el.setSyntaxMode) {
    el.setSyntaxMode.addEventListener('change', () => {
      state.settings.syntaxMode = el.setSyntaxMode.value || 'auto';
      refreshEditorSyntaxPalette();
      persistSettings();
    });
  }

  el.setWordWrap.addEventListener('change', () => {
    state.settings.wordWrap = el.setWordWrap.checked;
    editorView.dispatch({
      effects: wrapCompartment.reconfigure(state.settings.wordWrap ? EditorView.lineWrapping : []),
    });
    persistSettings();
  });

  el.setReleaseMode.addEventListener('change', () => {
    state.settings.releaseMode = el.setReleaseMode.checked;
    persistSettings();
    if (state.project) {
      state.project.discConfig = Object.assign({}, state.project.discConfig, {
        release: state.settings.releaseMode,
      });
      scheduleAutosave();
      inspectorCtrl.render();
      isoStudioCtrl.render();
    }
  });

  el.setDefaultMedia.addEventListener('change', () => {
    state.settings.defaultMedia = el.setDefaultMedia.value;
    persistSettings();
    if (state.project) {
      state.project.discConfig = Object.assign({}, state.project.discConfig, {
        mediaType: state.settings.defaultMedia,
      });
      scheduleAutosave();
      isoStudioCtrl.render();
    }
  });

  el.setPackPak.addEventListener('change', () => {
    state.settings.packPak = el.setPackPak.checked;
    persistSettings();
    if (state.project) {
      state.project.discConfig = Object.assign({}, state.project.discConfig, {
        loose: !state.settings.packPak,
      });
      scheduleAutosave();
      isoStudioCtrl.render();
    }
  });

  el.setAutoLogModal.addEventListener('change', () => {
    state.settings.autoOpenLogs = el.setAutoLogModal.checked;
    persistSettings();
  });

  el.btnCleanReset.addEventListener('click', async () => {
    if (!state.cleanResetArmed) {
      state.cleanResetArmed = true;
      el.btnCleanReset.classList.add('confirming');
      if (el.btnCleanResetLabel) el.btnCleanResetLabel.textContent = 'Click Again to Confirm Reset';
      state.cleanResetTimer = setTimeout(() => disarmCleanResetButton(), 4500);
      return;
    }
    await performCleanResetAndReload();
  });

  // CC0 Library Modal
  el.cc0Close.addEventListener('click', () => el.cc0Modal.classList.add('hidden'));
  el.cc0Search.addEventListener('input', () => {
    state.cc0Query = el.cc0Search.value;
    renderCc0Modal();
  });

  // Sectioned Examples Catalog Modal (`Load -> Open Example`)
  if (el.examplesModal) {
    el.examplesClose.addEventListener('click', () => closeExamplesModal());
    el.examplesModal.addEventListener('click', (e) => {
      if (e.target === el.examplesModal) closeExamplesModal();
    });
    if (el.examplesTabBasic) {
      el.examplesTabBasic.addEventListener('click', () => {
        state.examplesCategory = 'basic';
        state.examplesTier = 'ALL';
        renderExamplesModal();
      });
    }
    if (el.examplesTabAdvanced) {
      el.examplesTabAdvanced.addEventListener('click', () => {
        state.examplesCategory = 'advanced';
        state.examplesTier = 'ALL';
        renderExamplesModal();
      });
    }
    if (el.examplesSearch) {
      el.examplesSearch.addEventListener('input', () => {
        state.examplesQuery = el.examplesSearch.value;
        renderExamplesModal();
      });
    }
  }

  // Split Gutter Drag Resizer (double-click resets 48fr/52fr)
  let gutterDragging = false;
  el.splitGutter.addEventListener('pointerdown', (e) => {
    if (state.focusMode !== 'none') return;
    gutterDragging = true;
    el.splitGutter.setPointerCapture(e.pointerId);
  });
  el.splitGutter.addEventListener('pointermove', (e) => {
    if (!gutterDragging) return;
    const rect = el.workspaceSplit.getBoundingClientRect();
    const pct = Math.max(25, Math.min(72, ((e.clientX - rect.left) / rect.width) * 100));
    el.workspaceSplit.style.gridTemplateColumns = `${pct}% 10px minmax(0, 1fr)`;
  });
  el.splitGutter.addEventListener('pointerup', () => {
    gutterDragging = false;
    try { fitAddon.fit(); } catch (_) {}
  });
  el.splitGutter.addEventListener('dblclick', () => {
    el.workspaceSplit.style.gridTemplateColumns = '';
    try { fitAddon.fit(); } catch (_) {}
  });

  // Terminal Quick CLI buttons & form
  document.querySelectorAll('[data-cli-cmd]').forEach((btn) => {
    btn.addEventListener('click', () => runCitrineCliCommand(btn.dataset.cliCmd));
  });
  el.btnClearTerm.addEventListener('click', () => xterm.clear());
  el.ptyForm.addEventListener('submit', (e) => {
    e.preventDefault();
    const cmd = el.ptyInput.value.trim();
    if (!cmd) return;
    el.ptyInput.value = '';
    if (state.cliRunning) {
      pushPtyInput(cmd + '\n');
    } else {
      runCitrineCliCommand(cmd);
    }
  });

  // Global Drag-and-Drop (with deterministic cancel branch for OS Escape, viewport exit, dragend & pointer resume)
  let dragActive = false;
  const hasDraggedFiles = (ev) => {
    const dt = ev && ev.dataTransfer;
    if (!dt || !dt.types) return false;
    for (let i = 0; i < dt.types.length; i++) {
      if (dt.types[i] === 'Files') return true;
    }
    return false;
  };
  const cancelDragOverlay = () => {
    if (!dragActive && !document.body.classList.contains('studio-drag-active')) return;
    dragActive = false;
    document.body.classList.remove('studio-drag-active');
  };

  window.addEventListener('dragenter', (e) => {
    if (!hasDraggedFiles(e)) return;
    e.preventDefault();
    dragActive = true;
    document.body.classList.add('studio-drag-active');
  });
  window.addEventListener('dragover', (e) => {
    if (!hasDraggedFiles(e)) {
      if (dragActive) cancelDragOverlay();
      return;
    }
    e.preventDefault();
    if (!dragActive) {
      dragActive = true;
      document.body.classList.add('studio-drag-active');
    }
  });
  window.addEventListener('dragleave', (e) => {
    // When cancelling an OS drag (Esc / right-click) or leaving the browser viewport,
    // `relatedTarget` is null (or outside `documentElement`). Dismiss immediately!
    const rel = e.relatedTarget;
    const outOfBounds =
      e.clientX <= 0 ||
      e.clientY <= 0 ||
      e.clientX >= window.innerWidth ||
      e.clientY >= window.innerHeight;
    if (!rel || !document.documentElement.contains(rel) || outOfBounds) {
      cancelDragOverlay();
    }
  });
  window.addEventListener('dragend', cancelDragOverlay);
  window.addEventListener('blur', cancelDragOverlay);
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) cancelDragOverlay();
  });
  // Regular pointer/mouse/keyboard events never fire while an OS drag is active;
  // receiving one guarantees any prior drag was cancelled.
  window.addEventListener('pointermove', () => {
    if (dragActive) cancelDragOverlay();
  });
  window.addEventListener('mousemove', () => {
    if (dragActive) cancelDragOverlay();
  });
  window.addEventListener('pointerdown', () => {
    if (dragActive) cancelDragOverlay();
  });
  window.addEventListener('contextmenu', () => {
    if (dragActive) cancelDragOverlay();
  });
  window.addEventListener('drop', async (e) => {
    const files = e.dataTransfer && e.dataTransfer.files;
    const hadFiles = Boolean((files && files.length > 0) || hasDraggedFiles(e));
    cancelDragOverlay();
    if (!hadFiles) return;
    e.preventDefault();
    if (files && files.length > 0) {
      await handleDroppedFiles(files);
    }
  });

  // Global Ctrl+Shift+R / Cmd+Shift+R triggers Play PS2 instead of browser hard-reload
  window.addEventListener('keydown', (e) => {
    if ((e.ctrlKey || e.metaKey) && e.shiftKey && (e.key === 'R' || e.key === 'r')) {
      e.preventDefault();
      buildAndPlayIso();
      return;
    }
    if (e.key === 'Escape') {
      if (dragActive || document.body.classList.contains('studio-drag-active')) {
        cancelDragOverlay();
        return;
      }
      const anyModalOpen =
        !el.compilerLogModal.classList.contains('hidden') ||
        !el.settingsModal.classList.contains('hidden') ||
        !el.cc0Modal.classList.contains('hidden') ||
        (el.examplesModal && !el.examplesModal.classList.contains('hidden'));
      if (anyModalOpen) {
        el.compilerLogModal.classList.add('hidden');
        el.settingsModal.classList.add('hidden');
        el.cc0Modal.classList.add('hidden');
        closeExamplesModal();
        disarmCleanResetButton();
      } else if (state.focusMode !== 'none') {
        setFocusMode('none');
      }
    }
  });

  window.addEventListener('resize', () => {
    if (state.activeRightPanel === 'terminal') {
      try { fitAddon.fit(); } catch (_) {}
    }
  });
}

async function bootStudioUi() {
  renderLoadTabShell();
  wireUiEvents();

  try {
    // 1. Check if launched locally via `citrine editor <project_dir>`
    try {
      const lpResp = await fetch('./api/local-project', { cache: 'no-store', credentials: 'same-origin' });
      if (lpResp.ok) {
        const lp = await lpResp.json();
        if (lp && lp.ok && lp.enabled) {
          const binaryFiles = {};
          for (const b of lp.binaryAssets || []) {
            binaryFiles[b.path] = {
              size: b.size,
              url: `./api/local-project/file?path=${encodeURIComponent(b.path)}`,
            };
          }
          if (lp.includeClibs) {
            docsCtrl.setIncludeClibs(true, false);
          }
          await activateProject({
            id: lp.id || 'local_project',
            name: lp.name || 'Local PS2 Project',
            entry: lp.entry || 'main.cr',
            exampleId: null,
            mountedExtras: false,
            localDiskMounted: true,
            localRootPath: lp.root_path || '',
            discConfig: buildDefaultDiscConfig(),
            textFiles: Object.assign({}, lp.textFiles || {}),
            binaryFiles,
          });
          return;
        }
      }
    } catch (_) {}

    // 2. Restore active single-workspace record from IndexedDB
    const activeRec = await loadProjectRecord(WORKSPACE_ID);
    if (activeRec) {
      await activateProject(activeRec);
      return;
    }

    // 3. One-time migration from legacy multi-project key if present
    try {
      const legacyId = localStorage.getItem(LEGACY_ACTIVE_KEY);
      if (legacyId) {
        const legacyRec = await loadProjectRecord(legacyId);
        localStorage.removeItem(LEGACY_ACTIVE_KEY);
        if (legacyRec) {
          legacyRec.id = WORKSPACE_ID;
          await activateProject(legacyRec);
          return;
        }
      }
    } catch (_) {}

    // 4. Default to `basic/01_the_program` (CITRINE_EXAMPLES[0])
    await activateProject(createProjectFromExample(CITRINE_EXAMPLES[0]));
  } finally {
    state.uiBooted = true;
    state.studioReady = Boolean(state.wasmReady && state.uiBooted && state.project && !window.__citrineResetting);
    if (state.studioReady) {
      docsCtrl.refreshGameDocs(false);
    }
  }
}

// Expose deterministic automation & inspection handle for headless browser E2E specs
let terminalLogRing = '';
const origTermWrite = xterm.write.bind(xterm);
xterm.write = (data, cb) => {
  terminalLogRing += typeof data === 'string' ? data : new TextDecoder().decode(data);
  if (terminalLogRing.length > 65536) terminalLogRing = terminalLogRing.slice(-65536);
  return origTermWrite(data, cb);
};
const origTermWriteln = xterm.writeln.bind(xterm);
xterm.writeln = (data, cb) => {
  terminalLogRing += (typeof data === 'string' ? data : new TextDecoder().decode(data)) + '\n';
  if (terminalLogRing.length > 65536) terminalLogRing = terminalLogRing.slice(-65536);
  return origTermWriteln(data, cb);
};

window.__citrineStudio = {
  getState: () => ({
    studioReady: state.studioReady,
    busy: state.busy,
    cliRunning: state.cliRunning,
    projectId: state.project ? state.project.id : null,
    projectName: state.project ? state.project.name : null,
    exampleId: state.project ? state.project.exampleId : null,
    githubSource: state.project ? state.project.githubSource || null : null,
    activeFile: state.activeFile,
    openEditorTabs: state.openTabs.slice(),
    activeRightPanel: state.activeRightPanel,
    focusMode: state.focusMode,
    sourceCodeFiles: listSourceCodeFiles(),
    gameAssetsCount: listAllGameAssets().filter((a) => !a.isCache).length,
    gameAssetPaths: listAllGameAssets().filter((a) => !a.isCache).map((a) => a.path),
    textFileNames: state.project ? Object.keys(state.project.textFiles).sort() : [],
    binaryFileNames: state.project ? Object.keys(state.project.binaryFiles).sort() : [],
    examplesCount: CITRINE_EXAMPLES.length,
    cc0Count: CITRINE_CC0_LIBRARY.length,
    lastIsoBytes: state.lastIsoResult ? state.lastIsoResult.iso_bytes : 0,
    lastIsoSectors: state.lastIsoResult ? state.lastIsoResult.total_sectors : 0,
    lastCompileOk: Boolean(inspectorCtrl.lastReport && inspectorCtrl.lastReport.ok),
    compilerLogsCount: state.buildLogs.length,
    settings: Object.assign({}, state.settings),
  }),
  getEditorCode: () => editorView.state.doc.toString(),
  setEditorCode: (code) => {
    setEditorDocument(state.activeFile, code);
    if (state.project && isCodeEditorFile(state.activeFile)) {
      state.project.textFiles[state.activeFile] = code;
      scheduleAutosave();
    }
  },
  createFile: (relPath, content = null) => createNewSourceFile(relPath, content),
  getProjectTextFile: (rel) => (state.project ? state.project.textFiles[rel] : undefined),
  getTerminalText: () => terminalLogRing,
  getCompilerLogs: () => state.buildLogs.slice(),
  openCompilerLogs: () => openCompilerLogModal(),
  sendPtyInput: (txt) => pushPtyInput(txt),
  compile: () => compileCurrentWorkspace(),
  buildIso: (autoDl = false) => buildAndDownloadIso(autoDl),
  format: () => formatCurrentEditorFile(),
  runCli: (cmd) => runCitrineCliCommand(cmd),
  switchPanel: (p) => switchRightPanel(p),
  setFocusMode: (m) => setFocusMode(m),
  getFocusMode: () => state.focusMode,
  getSyntaxState: () => {
    const scheme = getActiveSyntaxScheme();
    const tokenSpans = Array.from(el.editorMount.querySelectorAll('.cm-content span[class]')).map((sp) => ({
      cls: sp.className,
      text: sp.textContent.slice(0, 32),
      color: getComputedStyle(sp).color,
    }));
    return {
      syntaxMode: state.settings.syntaxMode || 'auto',
      paletteKind: scheme ? scheme.paletteKind : null,
      isDark: scheme ? scheme.isDark : false,
      vars: scheme ? Object.assign({}, scheme.vars) : {},
      tokenSpanCount: tokenSpans.length,
      distinctColorsCount: new Set(tokenSpans.map((t) => t.color)).size,
      sampleTokens: tokenSpans.slice(0, 24),
    };
  },
  loadExample: (id) => {
    const found =
      CITRINE_EXAMPLES.find((e) => e.id === id || e.slug === id) || null;
    return loadExampleIntoWorkspace(found ? found.id : id);
  },
  openExamplesModal: (cat = null) => openExamplesModal(cat),
  closeExamplesModal: () => closeExamplesModal(),
  getExamplesModalState: () => ({
    open: Boolean(el.examplesModal && !el.examplesModal.classList.contains('hidden')),
    category: state.examplesCategory,
    tier: state.examplesTier,
    query: state.examplesQuery,
    basicCount: getBasicExamplesCount(),
    advancedCount: getAdvancedExamplesCount(),
    shownCardsCount: el.examplesContent ? el.examplesContent.querySelectorAll('[data-open-example]').length : 0,
  }),
  loadGitHubRepo: (spec, opts = {}) => loadProjectFromGitHub(spec, opts),
  createProjectZipBlob: async () => {
    const allFiles = await materializeFullWorkspaceMap();
    return await createProjectZipBlob(allFiles);
  },
  loadProjectZipFile: (file) => loadProjectFromZipFile(file),
  cleanReset: () => performCleanResetAndReload(),
  openFile: (rel) => openFileInStudio(rel),
  getCursorLine: () => editorView.state.doc.lineAt(editorView.state.selection.main.head).number,
  openDocs: async (scope = 'game', targetId = null) => {
    switchRightPanel('docs');
    await docsCtrl.refreshGameDocs(true);
    docsCtrl.setScope(scope, targetId);
  },
  refreshDocs: () => docsCtrl.refreshGameDocs(true),
  playIso: () => buildAndPlayIso(),
  bootElf: () => quickBootCompiledElf(),
  getEmulatorState: () => emulatorCtrl.getAutomationState(),
  loadEmulatorBiosBytes: (bytes, name = 'scph39001.bin') => emulatorCtrl.ingestUserBiosFile(bytes, name),
  inspectEmulatorPadState: (port = 0) => emulatorCtrl.callHost('test-pad-snapshot', { port }),
  unloadEmulator: () => emulatorCtrl.unloadHost(),
  getDocsState: () => ({
    scope: docsCtrl.scope,
    selectedId: docsCtrl.selectedId,
    navCollapsed: docsCtrl.navCollapsed,
    collapsedZones: Array.from(docsCtrl.collapsedZones || []),
    gameTypesCount: docsCtrl.gameDocs && docsCtrl.gameDocs.types ? docsCtrl.gameDocs.types.length : 0,
    gameTypeNames: docsCtrl.gameDocs && docsCtrl.gameDocs.types ? docsCtrl.gameDocs.types.map((t) => t.full_name) : [],
    gamePagesCount: docsCtrl.gameDocs && docsCtrl.gameDocs.pages ? docsCtrl.gameDocs.pages.length : 0,
    guidesCount: Number(document.getElementById('docs-cnt-guides')?.textContent || 0),
    apiCount: Number(document.getElementById('docs-cnt-api')?.textContent || 0),
    articleTitle: document.querySelector('#docs-article .docs-title')?.textContent || '',
  }),
};

bootStudioUi();
