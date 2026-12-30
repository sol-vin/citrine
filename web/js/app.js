// =============================================================================
// Citrine Web Studio — Main Browser IDE, Asset Workbench & ISO Orchestrator
// =============================================================================
// Connects:
//   - CodeMirror 6 Multi-File Crystal & YAML Editor + Inline Diagnostics
//   - Dual-Tier Persistent Browser Storage (`storage.js`: IndexedDB + OPFS)
//   - All 24 PlayStation 2 SDK Examples (`01`..`24`) with Lazy Media Hydration
//     & Optional Full-Album / Extra Showcase Pack Mounts
//   - Verified CC0-1.0 Public Domain Starter Asset Library + Auto `CREDITS.txt`
//   - `citrine_studio.worker.js` + `citrine_tool_compiler.worker.js`
//   - 4 Production Tabs: Hardware Inspector, Asset Workbench, Disc & ISO Studio,
//     and Interactive `xterm.js` Virtual PTY (`citrine` CLI & `citrine ui` TUI)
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
import { encodeWorkspaceToHash, decodeWorkspaceFromHash } from './share.js';
import {
  isTextPath,
  formatBytes,
  listProjects,
  loadProjectRecord,
  saveProjectRecord,
  writeBinaryAsset,
  readBinaryAsset,
  deleteBinaryAsset,
  hydrateLazyBinaryAssets,
  getOpfsBuildIsoFile,
  appendCc0Attribution,
  extractZipArchive,
  createProjectZipBlob,
  triggerDownloadFileOrBlob,
} from './storage.js';
import { AssetWorkbenchController } from './workbench.js';
import { IsoStudioController } from './iso_studio.js';
import { HardwareInspectorController } from './inspector.js';
import { DocsViewerController } from './docs_viewer.js';

const ACTIVE_PROJECT_KEY = 'citrine_active_project_id_v1';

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

const state = {
  studioReady: false,
  busy: false,
  projects: [],
  project: null, // { id, name, entry, exampleId, mountedExtras, discConfig, textFiles, binaryFiles }
  openTabs: [],
  activeFile: 'main.cr',
  activeRightPanel: 'inspector',
  lastIsoResult: null,
  examplesTier: 'ALL',
  examplesQuery: '',
  cc0Category: 'ALL',
  cc0Query: '',
  cliRunning: false,
};

// DOM References
const el = {
  statusPill: document.getElementById('status-pill'),
  statusText: document.getElementById('status-text'),
  versionLabel: document.getElementById('studio-version-label'),
  headerCmd: document.getElementById('header-terminal-cmd'),
  selProjects: document.getElementById('sel-projects'),
  btnNewProject: document.getElementById('btn-new-project'),
  btnCompile: document.getElementById('btn-compile'),
  btnBuildIso: document.getElementById('btn-build-iso'),
  btnFormat: document.getElementById('btn-format'),
  btnSaveLocal: document.getElementById('btn-save-local'),
  btnSaveLocalLabel: document.getElementById('btn-save-local-label'),
  btnHeaderDocs: document.getElementById('btn-header-docs'),
  btnExamples: document.getElementById('btn-examples-modal'),
  btnMountExtras: document.getElementById('btn-mount-extras'),
  btnMountExtrasLabel: document.getElementById('btn-mount-extras-label'),
  btnCc0: document.getElementById('btn-cc0-modal'),
  btnTreeCc0: document.getElementById('btn-tree-cc0'),
  btnExportZip: document.getElementById('btn-export-zip'),
  btnShare: document.getElementById('btn-share'),
  btnShareLabel: document.getElementById('btn-share-label'),
  btnPaletteCatalog: document.getElementById('btn-palette-catalog'),

  projectTitleBanner: document.getElementById('project-title-banner'),
  btnToggleExplorer: document.getElementById('btn-toggle-explorer'),
  editorBodySplit: document.getElementById('editor-body-split'),
  explorerTree: document.getElementById('explorer-tree'),
  fileTabs: document.getElementById('file-tabs'),
  btnAddFile: document.getElementById('btn-add-file'),
  inpUploadFiles: document.getElementById('inp-upload-files'),
  editorMount: document.getElementById('editor-mount'),
  cursorPos: document.getElementById('cursor-pos'),
  entryIndicator: document.getElementById('entry-indicator'),

  workspaceSplit: document.getElementById('workspace-split'),
  editorWindow: document.getElementById('editor-window'),
  outputWindow: document.getElementById('output-window'),
  splitGutter: document.getElementById('split-gutter'),
  btnMaxEditor: document.getElementById('btn-max-editor'),
  btnMaxOutput: document.getElementById('btn-max-output'),

  panelTabs: document.getElementById('studio-panel-tabs'),
  progressStrip: document.getElementById('progress-strip'),
  progressStage: document.getElementById('progress-stage-label'),
  progressDetail: document.getElementById('progress-detail-label'),
  progressFill: document.getElementById('progress-bar-fill'),

  panelInspector: document.getElementById('panel-inspector'),
  panelWorkbench: document.getElementById('panel-workbench'),
  panelIso: document.getElementById('panel-iso'),
  panelDocs: document.getElementById('panel-docs'),
  panelTerminal: document.getElementById('panel-terminal'),

  termHost: document.getElementById('terminal-output'),
  ptyForm: document.getElementById('pty-cmd-form'),
  ptyInput: document.getElementById('pty-cmd-input'),
  btnClearTerm: document.getElementById('btn-clear-term'),

  examplesModal: document.getElementById('examples-modal-overlay'),
  examplesClose: document.getElementById('examples-modal-close'),
  examplesTierBar: document.getElementById('examples-tier-bar'),
  examplesSearch: document.getElementById('examples-search-input'),
  examplesGrid: document.getElementById('examples-catalog-grid'),

  cc0Modal: document.getElementById('cc0-modal-overlay'),
  cc0Close: document.getElementById('cc0-modal-close'),
  cc0CatBar: document.getElementById('cc0-cat-bar'),
  cc0Search: document.getElementById('cc0-search-input'),
  cc0Grid: document.getElementById('cc0-catalog-grid'),
};

function escHtml(s) {
  return String(s == null ? '' : s)
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function setStatusBadge(kind, text) {
  el.statusPill.className = `header-status-badge status-${kind}`;
  el.statusText.textContent = text;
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
// 1. CodeMirror 6 Editor Initialization
// -----------------------------------------------------------------------------
const langCompartment = new Compartment();
const crystalLang = StreamLanguage.define(crystal);
const yamlLang = StreamLanguage.define(yaml);
const studioHighlight = HighlightStyle.define([
  { tag: tags.keyword, fontWeight: '700' },
  { tag: [tags.typeName, tags.className, tags.namespace], fontWeight: '700' },
  { tag: [tags.comment, tags.lineComment], fontStyle: 'italic', opacity: '0.68' },
  { tag: [tags.string, tags.special(tags.string)], textDecoration: 'none' },
]);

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
      syntaxHighlighting(studioHighlight, { fallback: true }),
      bracketMatching(),
      closeBrackets(),
      autocompletion(),
      rectangularSelection(),
      crosshairCursor(),
      highlightActiveLine(),
      highlightSelectionMatches(),
      lintGutter(),
      langCompartment.of(crystalLang),
      keymap.of([
        {
          key: 'Mod-Enter',
          run: () => {
            compileCurrentWorkspace();
            return true;
          },
        },
        {
          key: 'Mod-Shift-b',
          run: () => {
            buildAndDownloadIso();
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
        if (update.docChanged && !suppressEditorSave && state.project && isTextPath(state.activeFile)) {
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

function setEditorDocument(relPath, content) {
  suppressEditorSave = true;
  const isYml = /\.ya?ml$/i.test(relPath);
  editorView.dispatch({
    changes: { from: 0, to: editorView.state.doc.length, insert: content || '' },
    effects: langCompartment.reconfigure(isYml ? yamlLang : crystalLang),
  });
  editorView.dispatch(setDiagnostics(editorView.state, []));
  suppressEditorSave = false;
}

function applyCompileDiagnostic(errObj) {
  if (!errObj || !errObj.line) {
    editorView.dispatch(setDiagnostics(editorView.state, []));
    return;
  }
  const lineNum = Math.max(1, Math.min(editorView.state.doc.lines, Number(errObj.line) || 1));
  const lineInfo = editorView.state.doc.line(lineNum);
  const colOff = Math.max(0, Math.min(lineInfo.length, (Number(errObj.column) || 1) - 1));
  const from = lineInfo.from + colOff;
  const to = Math.min(lineInfo.to, from + Math.max(1, Number(errObj.size) || lineInfo.length - colOff || 1));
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
// 2. Interactive `xterm.js` Terminal & Virtual PTY (`SharedArrayBuffer`)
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
xterm.writeln('Type a command below or click a QUICK CLI pill (including full-screen \x1b[1mcitrine ui\x1b[0m Opal TUI!).\r\n');

// -----------------------------------------------------------------------------
// 3. Dedicated Studio Worker RPC Client
// -----------------------------------------------------------------------------
const studioWorker = new Worker(new URL('./citrine_studio.worker.js', import.meta.url), { type: 'module' });
let nextReqId = 1;
const pendingRpc = new Map();

function callWorker(cmd, payload = {}, transfers = []) {
  return new Promise((resolve, reject) => {
    const requestId = nextReqId++;
    pendingRpc.set(requestId, { resolve, reject });
    studioWorker.postMessage(Object.assign({ cmd, requestId }, payload), transfers);
  });
}

studioWorker.onmessage = async (ev) => {
  const msg = ev.data || {};
  if (msg.type === 'boot-status') {
    setStatusBadge('booting', msg.text);
    showProgress(msg.text, msg.percent || 50, 'Boot');
    return;
  }
  if (msg.type === 'boot-error') {
    setStatusBadge('error', 'WASM Boot Failed');
    hideProgress();
    xterm.writeln(`\r\n\x1b[31m[Boot Error] ${msg.error}\x1b[0m`);
    return;
  }
  if (msg.type === 'ready') {
    state.studioReady = true;
    hideProgress();
    const v = msg.version || {};
    el.versionLabel.textContent = `Citrine v${v.citrine_version || '0.3'} • Crystal ${v.crystal_version || '1.23'} • ${v.media_version || 'FFmpeg 7.1.1'}`;
    setStatusBadge('ready', msg.fromCache ? 'Studio Ready (Cached)' : 'Studio Ready');
    xterm.writeln(`[Ready] Citrine v${v.citrine_version} (${v.media_version}) initialized.\r\n`);
    if (state.project) {
      docsCtrl.refreshGameDocs(false);
    }
    return;
  }
  if (msg.type === 'status') {
    setStatusBadge('running', msg.text);
    showProgress(msg.text, 65, 'Toolchain');
    return;
  }
  if (msg.type === 'tool-emitted-files' && state.project && Array.isArray(msg.files)) {
    for (const f of msg.files) {
      if (f.path.startsWith('.citrine/cache/tool_manifest') || f.path.startsWith('.citrine/cache/sessions/')) continue;
      await writeBinaryAsset(state.project.id, f.path, f.bytes);
      state.project.binaryFiles[f.path] = { size: f.size };
    }
    await saveProjectRecord(state.project);
    renderExplorerTree();
    return;
  }
  if (msg.type === 'pty-stdout') {
    xterm.write(msg.text);
    return;
  }
  if (msg.type === 'pty-stderr') {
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
// 4. Right-Pane Controllers (Inspector, Asset Workbench, Disc & ISO Studio)
// -----------------------------------------------------------------------------
function switchRightPanel(panelName) {
  state.activeRightPanel = panelName;
  el.panelTabs.querySelectorAll('.panel-tab').forEach((btn) => {
    btn.classList.toggle('active', btn.dataset.panel === panelName);
  });
  el.panelInspector.classList.toggle('hidden', panelName !== 'inspector');
  el.panelWorkbench.classList.toggle('hidden', panelName !== 'workbench');
  el.panelIso.classList.toggle('hidden', panelName !== 'iso');
  if (el.panelDocs) {
    el.panelDocs.classList.toggle('hidden', panelName !== 'docs');
  }
  el.panelTerminal.classList.toggle('hidden', panelName !== 'terminal');
  if (panelName === 'docs' && state.studioReady && state.project) {
    docsCtrl.refreshGameDocs(true);
  }
  if (panelName === 'terminal') {
    setTimeout(() => {
      try { fitAddon.fit(); } catch (_) {}
      if (ptyCtrl) {
        Atomics.store(ptyCtrl, PTY_COLS, xterm.cols || 80);
        Atomics.store(ptyCtrl, PTY_ROWS, xterm.rows || 24);
      }
    }, 20);
  }
}

const inspectorCtrl = new HardwareInspectorController(el.panelInspector, {
  compileAndInspect: (sym, cnt) => compileCurrentWorkspace(sym, cnt),
});

const workbenchCtrl = new AssetWorkbenchController(el.panelWorkbench, {
  openCc0Modal: () => openCc0Modal(),
  triggerUpload: () => el.inpUploadFiles.click(),
  copySnippet: async (code) => {
    try {
      await navigator.clipboard.writeText(code);
      setStatusBadge('ready', 'Copied Citrine snippet!');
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
        setStatusBadge('error', 'Conversion Failed');
        xterm.writeln(`\r\n\x1b[31m[Convert Error] ${(res && res.error) || 'Failed'}\x1b[0m`);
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
      renderExplorerTree();
      setStatusBadge('ready', `Built ${outRel} (${res.elapsed_ms} ms)`);
      await workbenchCtrl.openAsset(outRel);
    } finally {
      hideProgress();
    }
  },
});

const isoStudioCtrl = new IsoStudioController(el.panelIso, {
  getDiscConfig: () =>
    (state.project && state.project.discConfig) || { mediaType: 'auto', loose: false, release: false },
  setDiscConfig: (cfg) => {
    if (!state.project) return;
    state.project.discConfig = Object.assign({}, state.project.discConfig, cfg);
    scheduleAutosave();
  },
  buildIso: () => buildAndDownloadIso(false),
  downloadLastIso: () => downloadBuiltIsoNow(),
});

const docsCtrl = new DocsViewerController(el.panelDocs, {
  extractGameDocs: async () => {
    if (!state.studioReady || !state.project) return null;
    return await callWorker('extract-docs', {
      files: state.project.textFiles,
      clean: true,
      projectName: state.project.name,
      entry: state.project.entry || 'main.cr',
    });
  },
  jumpToSource: async (relFile, lineNumber) => {
    if (!state.project || !relFile) return;
    let targetFile = relFile;
    if (state.project.textFiles[targetFile] === undefined) {
      const match = Object.keys(state.project.textFiles).find(
        (k) => k === relFile || k.endsWith(`/${relFile}`)
      );
      if (match) targetFile = match;
    }
    if (state.project.textFiles[targetFile] === undefined) return;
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
    const allPaths = [
      ...Object.keys(state.project.binaryFiles || {}),
      ...Object.keys(state.project.textFiles || {}),
    ];
    const clean = String(assetRef).replace(/^\.?\//, '');
    const match =
      allPaths.find((p) => p === clean) ||
      allPaths.find((p) => p === `assets/${clean}`) ||
      allPaths.find((p) => p.endsWith(`/${clean}`) || p.endsWith(clean));
    if (match) {
      await openFileInStudio(match);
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
// 5. Project & File Management (IndexedDB + OPFS + Lazy Media Hydration)
// -----------------------------------------------------------------------------
function scheduleAutosave() {
  if (!state.project) return;
  clearTimeout(autosaveTimer);
  autosaveTimer = setTimeout(() => {
    saveProjectRecord(state.project).catch(() => {});
  }, 350);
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
    const resp = await fetch(meta.url, { credentials: 'same-origin' });
    if (resp.ok) {
      const bytes = new Uint8Array(await resp.arrayBuffer());
      await writeBinaryAsset(state.project.id, relPath, bytes);
      return bytes;
    }
  }
  return new Uint8Array(0);
}

async function materializeFullWorkspaceMap() {
  showProgress('Hydrating workspace assets…', 30, 'OPFS');
  const hydratedBins = await hydrateLazyBinaryAssets(state.project, (txt, pct) => {
    showProgress(txt, pct, 'Lazy Media');
  });
  return Object.assign({}, hydratedBins, state.project.textFiles);
}

function createProjectFromExample(ex) {
  const id = `ex_${ex.id}`;
  const binaryFiles = {};
  for (const b of ex.binaryAssets || []) {
    binaryFiles[b.path] = { size: b.size, url: b.url, sha: b.sha };
  }
  return {
    id,
    name: ex.title,
    entry: ex.entry || 'main.cr',
    exampleId: ex.id,
    mountedExtras: false,
    discConfig: { mediaType: 'auto', loose: false, release: false },
    textFiles: Object.assign({}, ex.files),
    binaryFiles,
  };
}

async function activateProject(proj) {
  state.project = proj;
  state.lastIsoResult = null;
  isoStudioCtrl.setBuildReport(null);
  localStorage.setItem(ACTIVE_PROJECT_KEY, proj.id);

  await saveProjectRecord(proj);
  state.projects = await listProjects();
  renderProjectDropdown();

  el.projectTitleBanner.textContent = proj.name;
  el.entryIndicator.textContent = `Entry: ${proj.entry || 'main.cr'}`;
  el.headerCmd.textContent = `citrine iso ${proj.entry || 'main.cr'} -o ${proj.exampleId || proj.id}.iso`;

  updateMountExtrasButton();
  if (el.btnSaveLocal) {
    el.btnSaveLocal.classList.toggle('hidden', !proj.localDiskMounted);
  }

  const entryName = proj.entry || 'main.cr';
  const textKeys = Object.keys(proj.textFiles).sort();
  const orderedTabs =
    proj.textFiles[entryName] !== undefined
      ? [entryName, ...textKeys.filter((k) => k !== entryName)]
      : textKeys;
  state.openTabs = orderedTabs.slice(0, 5);
  const firstTab = state.openTabs[0] || entryName;
  openFileInStudio(firstTab);
  renderExplorerTree();

  if (state.studioReady) {
    docsCtrl.refreshGameDocs(false);
  }
}

function updateMountExtrasButton() {
  const proj = state.project;
  if (!proj || !proj.exampleId) {
    el.btnMountExtras.classList.add('hidden');
    return;
  }
  const ex = CITRINE_EXAMPLES.find((e) => e.id === proj.exampleId);
  if (!ex || !Array.isArray(ex.optionalAssets) || ex.optionalAssets.length === 0 || proj.mountedExtras) {
    el.btnMountExtras.classList.add('hidden');
    return;
  }
  const extraBytes = ex.optionalAssets.reduce((acc, a) => acc + (a.size || 0), 0);
  const label =
    ex.id === '10_cd_player'
      ? `[ + FULL 13-TRACK ALBUM (${formatBytes(extraBytes)}) ]`
      : `[ + MOUNT ALL ${ex.optionalAssets.length} EXTRA FORMATS (${formatBytes(extraBytes)}) ]`;
  el.btnMountExtrasLabel.textContent = label;
  el.btnMountExtras.classList.remove('hidden');
}

async function mountOptionalExampleAssets() {
  const proj = state.project;
  if (!proj || !proj.exampleId) return;
  const ex = CITRINE_EXAMPLES.find((e) => e.id === proj.exampleId);
  if (!ex || !ex.optionalAssets) return;

  for (const asset of ex.optionalAssets) {
    proj.binaryFiles[asset.path] = { size: asset.size, url: asset.url, sha: asset.sha };
  }

  // If 23_model_viewer, add the extra CC0 format `add_model` lines to `main.cr`
  if (ex.id === '23_model_viewer' && proj.textFiles['main.cr']) {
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
  } else if (ex.id === '24_font_explorer' && proj.textFiles['main.cr']) {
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
  await hydrateLazyBinaryAssets(proj, (txt, pct) => showProgress(txt, pct, 'Full Pack'));
  hideProgress();
  await saveProjectRecord(proj);
  updateMountExtrasButton();
  renderExplorerTree();
  setStatusBadge('ready', `Mounted ${ex.optionalAssets.length} extra assets!`);
}

function renderProjectDropdown() {
  const opts = [];
  for (const p of state.projects) {
    const sel = state.project && p.id === state.project.id ? 'selected' : '';
    opts.push(`<option value="${escHtml(p.id)}" ${sel}>${escHtml(p.name)}</option>`);
  }
  el.selProjects.innerHTML = opts.join('');
}

function renderFileTabs() {
  if (!state.project) return;
  el.fileTabs.innerHTML = state.openTabs
    .map((path) => {
      const active = path === state.activeFile ? 'active' : '';
      const base = path.includes('/') ? path.slice(path.lastIndexOf('/') + 1) : path;
      const closeBtn =
        path !== state.project.entry
          ? `<span class="file-tab-close" data-close-tab="${escHtml(path)}" title="Close tab">×</span>`
          : '';
      return `<button type="button" class="file-tab ${active}" data-open-tab="${escHtml(path)}" title="${escHtml(path)}">${escHtml(base)} ${closeBtn}</button>`;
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

function renderExplorerTree() {
  if (!state.project) return;
  const textPaths = Object.keys(state.project.textFiles).sort();
  const binPaths = Object.keys(state.project.binaryFiles)
    .filter((p) => !p.startsWith('.citrine/'))
    .sort();
  const cachePaths = Object.keys(state.project.binaryFiles)
    .filter((p) => p.startsWith('.citrine/'))
    .sort();

  const renderGroup = (title, list, isBin) => {
    if (list.length === 0) return '';
    const items = list
      .map((p) => {
        const active = p === state.activeFile ? 'active' : '';
        const sz = isBin
          ? formatBytes((state.project.binaryFiles[p] && state.project.binaryFiles[p].size) || 0)
          : formatBytes((state.project.textFiles[p] || '').length);
        const canDel = p !== state.project.entry;
        return `
          <div class="tree-item ${active}" data-tree-path="${escHtml(p)}" data-tree-bin="${isBin ? '1' : '0'}">
            <span class="tree-item-name" title="${escHtml(p)}">${p === state.project.entry ? '★ ' : ''}${escHtml(p)}</span>
            <span class="tree-item-meta">${sz}</span>
            ${canDel ? `<button type="button" class="tree-item-del" data-del-path="${escHtml(p)}" title="Delete file">×</button>` : ''}
          </div>`;
      })
      .join('');
    return `<div class="tree-group-label">${escHtml(title)} (${list.length})</div>${items}`;
  };

  el.explorerTree.innerHTML =
    renderGroup('Source & Config', textPaths, false) +
    renderGroup('Project Assets', binPaths, true) +
    renderGroup('Compiled PS2 Cache', cachePaths, true);

  el.explorerTree.querySelectorAll('[data-tree-path]').forEach((row) => {
    row.addEventListener('click', (e) => {
      const delBtn = e.target.closest('[data-del-path]');
      if (delBtn) {
        e.stopPropagation();
        removeFileFromProject(delBtn.dataset.delPath);
        return;
      }
      openFileInStudio(row.dataset.treePath);
    });
  });
}

async function openFileInStudio(relPath) {
  if (!state.project) return;
  if (state.project.textFiles[relPath] !== undefined) {
    state.activeFile = relPath;
    if (!state.openTabs.includes(relPath)) state.openTabs.push(relPath);
    setEditorDocument(relPath, state.project.textFiles[relPath]);
    renderFileTabs();
    renderExplorerTree();
    // If `.json`/`.fnt`/`.bdf`/`.gltf`/`.dae`/`.obj` text-based asset, also preview in Asset Workbench!
    if (/\.(fnt|bdf|hex|gltf|dae|obj)$/i.test(relPath) || (/fonts/i.test(relPath) && /\.json$/i.test(relPath))) {
      switchRightPanel('workbench');
      workbenchCtrl.openAsset(relPath);
    }
    return;
  }

  // Binary or PS2 compiled asset -> open directly in Visual Asset Workbench!
  state.activeFile = relPath;
  renderExplorerTree();
  switchRightPanel('workbench');
  await workbenchCtrl.openAsset(relPath);
}

async function removeFileFromProject(relPath) {
  if (!state.project || relPath === state.project.entry) return;
  delete state.project.textFiles[relPath];
  if (state.project.binaryFiles[relPath]) {
    delete state.project.binaryFiles[relPath];
    await deleteBinaryAsset(state.project.id, relPath);
  }
  state.openTabs = state.openTabs.filter((t) => t !== relPath);
  await saveProjectRecord(state.project);
  if (state.activeFile === relPath) {
    openFileInStudio(state.project.entry);
  } else {
    renderFileTabs();
    renderExplorerTree();
  }
}

async function ingestWorkerSnapshotChanges(snapshot) {
  if (!state.project) return;
  const dec = new TextDecoder('utf-8');
  for (const rel of Object.keys(snapshot)) {
    if (rel.startsWith('.citrine/cache/tool_manifest')) continue;
    const bytes = snapshot[rel];
    if (isTextPath(rel) && bytes.byteLength < 512 * 1024) {
      state.project.textFiles[rel] = dec.decode(bytes);
    } else {
      await writeBinaryAsset(state.project.id, rel, bytes);
      state.project.binaryFiles[rel] = { size: bytes.byteLength };
    }
  }
  await saveProjectRecord(state.project);
  renderExplorerTree();
}

// -----------------------------------------------------------------------------
// 6. CoreToolchain Actions: Format, Compile & Inspect, Build & Download `.ISO`, CLI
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
    setStatusBadge('ready', 'Formatted Crystal source');
  } else if (res) {
    applyCompileDiagnostic(res);
    setStatusBadge('error', `Syntax error (Ln ${res.line})`);
  }
}

async function compileCurrentWorkspace(disasmSymbol = 'main', disasmCount = 96) {
  if (!state.project || state.busy) return;
  state.busy = true;
  setStatusBadge('running', 'Compiling PS2 BOOT.ELF…');
  showProgress('Compiling Crystal → Citrine-32 .cbc → R5900 BOOT.ELF…', 45, 'Compiler');

  try {
    const files = await materializeFullWorkspaceMap();
    const res = await callWorker('compile', {
      files,
      clean: true,
      entry: state.project.entry || 'main.cr',
      release: Boolean(state.project.discConfig && state.project.discConfig.release),
      disasmSymbol,
      disasmCount,
    });

    if (!res || !res.ok) {
      applyCompileDiagnostic(res);
      setStatusBadge('error', 'Compile Error');
      xterm.writeln(`\r\n\x1b[31m[Compile Error] ${(res && res.error) || 'Failed'}\x1b[0m`);
      return;
    }

    applyCompileDiagnostic(null);
    inspectorCtrl.setCompileReport(res);
    switchRightPanel('inspector');
    setStatusBadge('ready', `BOOT.ELF ready (${res.elapsed_ms} ms)`);
  } finally {
    state.busy = false;
    hideProgress();
  }
}

async function buildAndDownloadIso(autoDownload = true) {
  if (!state.project || state.busy) return;
  state.busy = true;
  setStatusBadge('running', 'Mastering PlayStation 2 .ISO…');
  showProgress('Compiling BOOT.ELF, packing CPA1 .PAK & mastering ISO9660/UDF…', 55, 'ISO Studio');

  try {
    const files = await materializeFullWorkspaceMap();
    const cfg = state.project.discConfig || {};
    const res = await callWorker('build-iso', {
      projectId: state.project.id,
      files,
      clean: true,
      entry: state.project.entry || 'main.cr',
      release: Boolean(cfg.release),
      loose: Boolean(cfg.loose),
      mediaType: cfg.mediaType || 'auto',
    });

    if (!res || !res.ok) {
      applyCompileDiagnostic(res);
      setStatusBadge('error', 'ISO Build Failed');
      xterm.writeln(`\r\n\x1b[31m[ISO Build Error] ${(res && res.error) || 'Failed'}\x1b[0m`);
      return;
    }

    applyCompileDiagnostic(null);
    state.lastIsoResult = res;
    isoStudioCtrl.setBuildReport(res);
    switchRightPanel('iso');
    setStatusBadge('ready', `Built .ISO (${formatBytes(res.iso_bytes)} in ${res.elapsed_ms} ms)`);
    xterm.writeln(
      `\r\n\x1b[32m[ISO Ready]\x1b[0m ${res.media_type} — ${formatBytes(res.iso_bytes)} (${res.total_sectors} sectors, ${res.elapsed_ms} ms)\r\n`
    );

    if (autoDownload) {
      await downloadBuiltIsoNow();
    }
  } finally {
    state.busy = false;
    hideProgress();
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
// 7. File Upload, Drag-and-Drop & `.ZIP` Import / Export
// -----------------------------------------------------------------------------
async function importUploadedFiles(fileList) {
  if (!state.project || !fileList || fileList.length === 0) return;

  // Check if user dropped a single `.iso` or `.pak` for inspection
  if (fileList.length === 1 && /\.(iso|pak)$/i.test(fileList[0].name)) {
    switchRightPanel('iso');
    await isoStudioCtrl.inspectExternalDiscOrPak(fileList[0]);
    return;
  }

  let firstImported = '';
  for (const file of fileList) {
    const bytes = new Uint8Array(await file.arrayBuffer());
    if (/\.zip$/i.test(file.name)) {
      const entries = await extractZipArchive(bytes);
      const dec = new TextDecoder('utf-8');
      for (const ent of entries) {
        if (isTextPath(ent.name) && ent.data.byteLength < 512 * 1024) {
          state.project.textFiles[ent.name] = dec.decode(ent.data);
        } else {
          await writeBinaryAsset(state.project.id, ent.name, ent.data);
          state.project.binaryFiles[ent.name] = { size: ent.data.byteLength };
        }
        if (!firstImported) firstImported = ent.name;
      }
    } else {
      const rel = isTextPath(file.name) ? file.name : `assets/${file.name}`;
      if (isTextPath(file.name) && bytes.byteLength < 512 * 1024) {
        state.project.textFiles[rel] = new TextDecoder('utf-8').decode(bytes);
      } else {
        await writeBinaryAsset(state.project.id, rel, bytes);
        state.project.binaryFiles[rel] = { size: bytes.byteLength };
      }
      if (!firstImported) firstImported = rel;
    }
  }

  await saveProjectRecord(state.project);
  renderExplorerTree();
  if (firstImported) openFileInStudio(firstImported);
  setStatusBadge('ready', `Imported ${fileList.length} item(s)`);
}

// -----------------------------------------------------------------------------
// 8. Modals: All 24 SDK Examples & Curated CC0-1.0 Starter Asset Library
// -----------------------------------------------------------------------------
function renderExamplesModal() {
  const tiers = ['ALL', ...Array.from(new Set(CITRINE_EXAMPLES.map((e) => e.tier)))];
  el.examplesTierBar.innerHTML = tiers
    .map(
      (t) =>
        `<button type="button" class="export-btn mini-btn ${state.examplesTier === t ? 'active' : ''}" data-ex-tier="${escHtml(t)}">[ ${escHtml(t.toUpperCase())} ]</button>`
    )
    .join('');
  el.examplesTierBar.querySelectorAll('[data-ex-tier]').forEach((b) => {
    b.addEventListener('click', () => {
      state.examplesTier = b.dataset.exTier;
      renderExamplesModal();
    });
  });

  const q = state.examplesQuery.trim().toLowerCase();
  const filtered = CITRINE_EXAMPLES.filter((e) => {
    if (state.examplesTier !== 'ALL' && e.tier !== state.examplesTier) return false;
    if (!q) return true;
    return (
      e.id.toLowerCase().includes(q) ||
      e.title.toLowerCase().includes(q) ||
      e.summary.toLowerCase().includes(q) ||
      e.tier.toLowerCase().includes(q)
    );
  });

  el.examplesGrid.innerHTML = filtered
    .map((ex) => {
      const binBytes = (ex.binaryAssets || []).reduce((s, a) => s + (a.size || 0), 0);
      const optCount = (ex.optionalAssets || []).length;
      return `
        <div class="cc0-card">
          <div>
            <div class="cc0-card-head">
              <span>${escHtml(ex.title)}</span>
              <span class="cc0-license-pill">${escHtml(ex.tier)}</span>
            </div>
            <p class="wb-muted" style="margin-top:0.3rem">${escHtml(ex.summary)}</p>
          </div>
          <div>
            <div class="cc0-credit-box">
              Files: ${Object.keys(ex.files).length} Crystal • Media: ${binBytes > 0 ? formatBytes(binBytes) : '0 B (Instant)'}
              ${ex.usesMacroTools ? ' • Macro Tool' : ''}${optCount > 0 ? ` • +${optCount} optional extras` : ''}
            </div>
            <div class="cc0-card-actions" style="margin-top:0.4rem">
              <button type="button" class="export-btn mini-btn mini-btn-accent" data-open-example="${escHtml(ex.id)}">[ OPEN IN STUDIO ]</button>
            </div>
          </div>
        </div>
      `;
    })
    .join('');

  el.examplesGrid.querySelectorAll('[data-open-example]').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const ex = CITRINE_EXAMPLES.find((e) => e.id === btn.dataset.openExample);
      if (!ex) return;
      el.examplesModal.classList.add('hidden');
      const existing = await loadProjectRecord(`ex_${ex.id}`);
      const proj = existing || createProjectFromExample(ex);
      await activateProject(proj);
    });
  });
}

function openCc0Modal() {
  renderCc0Modal();
  el.cc0Modal.classList.remove('hidden');
}

function renderCc0Modal() {
  const cats = [
    { id: 'ALL', label: 'ALL CC0' },
    { id: 'models', label: '3D MODELS (6 FORMATS)' },
    { id: 'fonts', label: 'FONTS (8 FORMATS)' },
    { id: 'textures', label: 'TEXTURES & SPRITES' },
    { id: 'sfx', label: 'SOUND EFFECTS' },
    { id: 'music', label: 'MUSIC LOOPS' },
    { id: 'video', label: 'FMV VIDEO' },
  ];
  el.cc0CatBar.innerHTML = cats
    .map(
      (c) =>
        `<button type="button" class="export-btn mini-btn ${state.cc0Category === c.id ? 'active' : ''}" data-cc0-cat="${c.id}">[ ${c.label} ]</button>`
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
          <div class="cc0-credit-box" style="margin-top:0.35rem">
            <div><strong>Author:</strong> ${escHtml(it.author)}</div>
            <div><strong>Pack:</strong> <a href="${escHtml(it.sourceUrl)}" target="_blank" rel="noopener">${escHtml(it.pack)}</a></div>
            <div><strong>File:</strong> <code>${escHtml(it.filename)}</code> (${formatBytes(it.sizeBytes)})</div>
          </div>
        </div>
        <div class="cc0-card-actions">
          <button type="button" class="export-btn mini-btn mini-btn-accent" data-add-cc0="${escHtml(it.id)}">[ + ADD TO PROJECT ]</button>
          <button type="button" class="export-btn mini-btn" data-copy-cc0="${escHtml(it.id)}">[ COPY SNIPPET ]</button>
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
      btn.textContent = '[ IMPORTING… ]';
      try {
        const targetRel = `${item.targetDir}/${item.filename}`;
        const resp = await fetch(item.url, { credentials: 'same-origin' });
        if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching ${item.url}`);
        const bytes = new Uint8Array(await resp.arrayBuffer());

        if (isTextPath(targetRel) && bytes.byteLength < 512 * 1024) {
          state.project.textFiles[targetRel] = new TextDecoder('utf-8').decode(bytes);
        } else {
          await writeBinaryAsset(state.project.id, targetRel, bytes);
          state.project.binaryFiles[targetRel] = { size: bytes.byteLength, url: item.url };
        }

        for (const comp of item.companions || []) {
          const compRel = `${item.targetDir}/${comp.filename}`;
          const cr = await fetch(comp.url, { credentials: 'same-origin' });
          if (cr.ok) {
            const cb = new Uint8Array(await cr.arrayBuffer());
            if (isTextPath(compRel) && cb.byteLength < 512 * 1024) {
              state.project.textFiles[compRel] = new TextDecoder('utf-8').decode(cb);
            } else {
              await writeBinaryAsset(state.project.id, compRel, cb);
              state.project.binaryFiles[compRel] = { size: cb.byteLength, url: comp.url };
            }
          }
        }

        // Automatically record original author credit in `CREDITS.txt`!
        appendCc0Attribution(state.project.textFiles, item, targetRel);
        if (!state.openTabs.includes('CREDITS.txt')) state.openTabs.push('CREDITS.txt');

        await saveProjectRecord(state.project);
        renderFileTabs();
        renderExplorerTree();
        el.cc0Modal.classList.add('hidden');
        setStatusBadge('ready', `Added ${item.filename} + CREDITS.txt`);
        await openFileInStudio(targetRel);
      } catch (err) {
        setStatusBadge('error', 'CC0 Import Error');
        console.error(err);
      } finally {
        btn.disabled = false;
        btn.textContent = '[ + ADD TO PROJECT ]';
      }
    });
  });
}

// -----------------------------------------------------------------------------
// 9. UI Event Wiring & Initial Workspace Boot
// -----------------------------------------------------------------------------
function wireUiEvents() {
  if (window.PaletteEngine) {
    window.PaletteEngine.initDom();
    const syncPalette = (ev) => {
      const pe = window.PaletteEngine;
      const cols = (ev && ev.detail && ev.detail.colors) || (pe && pe.currentPalette ? pe.getResolvedColors(pe.currentPalette) : {});
      xterm.options.theme = buildXtermTheme(cols);
    };
    document.addEventListener('palettechange', syncPalette);
    syncPalette();
    if (el.btnPaletteCatalog) {
      el.btnPaletteCatalog.addEventListener('click', () => window.PaletteEngine.openPaletteModal());
    }
  }

  el.panelTabs.querySelectorAll('.panel-tab').forEach((btn) => {
    btn.addEventListener('click', () => switchRightPanel(btn.dataset.panel));
  });

  el.btnCompile.addEventListener('click', () => compileCurrentWorkspace());
  el.btnBuildIso.addEventListener('click', () => buildAndDownloadIso(true));
  el.btnFormat.addEventListener('click', () => formatCurrentEditorFile());
  el.btnMountExtras.addEventListener('click', () => mountOptionalExampleAssets());

  if (el.btnHeaderDocs) {
    el.btnHeaderDocs.addEventListener('click', () => switchRightPanel('docs'));
  }

  if (el.btnSaveLocal) {
    el.btnSaveLocal.addEventListener('click', async () => {
      if (!state.project || !state.project.localDiskMounted) return;
      el.btnSaveLocal.disabled = true;
      if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = '[ SAVING… ]';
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
            el.btnSaveLocalLabel.textContent = '[ SAVED TO DISK! ]';
            setTimeout(() => {
              el.btnSaveLocalLabel.textContent = '[ SAVE TO DISK ]';
            }, 1800);
          }
        } else {
          setStatusBadge('error', (data && data.error) || 'Disk save failed');
          if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = '[ SAVE TO DISK ]';
        }
      } catch (err) {
        setStatusBadge('error', 'Disk save error');
        if (el.btnSaveLocalLabel) el.btnSaveLocalLabel.textContent = '[ SAVE TO DISK ]';
      } finally {
        el.btnSaveLocal.disabled = false;
      }
    });
  }

  el.btnExamples.addEventListener('click', () => {
    renderExamplesModal();
    el.examplesModal.classList.remove('hidden');
  });
  el.examplesClose.addEventListener('click', () => el.examplesModal.classList.add('hidden'));
  el.examplesSearch.addEventListener('input', () => {
    state.examplesQuery = el.examplesSearch.value;
    renderExamplesModal();
  });

  el.btnCc0.addEventListener('click', () => openCc0Modal());
  el.btnTreeCc0.addEventListener('click', () => openCc0Modal());
  el.cc0Close.addEventListener('click', () => el.cc0Modal.classList.add('hidden'));
  el.cc0Search.addEventListener('input', () => {
    state.cc0Query = el.cc0Search.value;
    renderCc0Modal();
  });

  el.selProjects.addEventListener('change', async () => {
    const rec = await loadProjectRecord(el.selProjects.value);
    if (rec) await activateProject(rec);
  });

  el.btnNewProject.addEventListener('click', async () => {
    const rawName = prompt('New PlayStation 2 Project Name:', 'my_ps2_game');
    if (!rawName) return;
    const slug = rawName.trim().toLowerCase().replace(/[^a-z0-9_-]+/g, '_') || 'my_ps2_game';
    const id = `proj_${slug}_${Date.now().toString(36)}`;
    const starterCode = [
      'require "citrine"',
      '',
      `Citrine.init_window(640, 448, "${rawName.replace(/"/g, '')}")`,
      'Citrine.set_target_fps(60)',
      '',
      'frame = 0',
      'while Citrine.window_open?',
      '  frame += 1',
      '  Citrine.begin_drawing',
      '  Citrine.clear_background(Citrine::Color.new(18_u8, 20_u8, 30_u8, 255_u8))',
      `  Citrine.draw_text("${rawName.replace(/"/g, '')} // PlayStation 2", 40, 48, 20, Citrine::Color::RAYWHITE)`,
      '  Citrine.draw_circle(320 + (Math.cos(frame * 0.05) * 140).to_i, 240, 24, Citrine::Color::GOLD)',
      '  Citrine.end_drawing',
      'end',
      '',
      'Citrine.close_window',
      '',
    ].join('\n');
    await activateProject({
      id,
      name: rawName.trim(),
      entry: 'main.cr',
      exampleId: null,
      mountedExtras: false,
      discConfig: { mediaType: 'auto', loose: false, release: false },
      textFiles: { 'main.cr': starterCode },
      binaryFiles: {},
    });
  });

  el.btnAddFile.addEventListener('click', async () => {
    if (!state.project) return;
    const name = prompt('New workspace file path (e.g. src/player.cr or tools/pack.cr):', 'src/helper.cr');
    if (!name) return;
    const clean = name.trim().replace(/\\/g, '/').replace(/^\/+/, '');
    if (!clean) return;
    if (state.project.textFiles[clean] === undefined) {
      state.project.textFiles[clean] = `# ${clean}\n`;
      await saveProjectRecord(state.project);
    }
    openFileInStudio(clean);
  });

  el.inpUploadFiles.addEventListener('change', async () => {
    await importUploadedFiles(el.inpUploadFiles.files);
    el.inpUploadFiles.value = '';
  });

  el.btnExportZip.addEventListener('click', async () => {
    if (!state.project) return;
    showProgress('Packaging project .ZIP…', 70, 'ZIP');
    try {
      const allFiles = await materializeFullWorkspaceMap();
      const zipBlob = await createProjectZipBlob(allFiles);
      const slug = (state.project.exampleId || state.project.name || 'citrine_project')
        .toLowerCase()
        .replace(/[^a-z0-9_-]+/g, '_');
      await triggerDownloadFileOrBlob(zipBlob, `${slug}.zip`);
    } finally {
      hideProgress();
    }
  });

  el.btnShare.addEventListener('click', async () => {
    if (!state.project) return;
    const hash = await encodeWorkspaceToHash({
      name: state.project.name,
      entry: state.project.entry,
      files: state.project.textFiles,
    });
    history.replaceState(null, '', hash);
    try {
      await navigator.clipboard.writeText(location.href);
      el.btnShareLabel.textContent = '[ COPIED URL! ]';
      setTimeout(() => { el.btnShareLabel.textContent = '[ SHARE ]'; }, 2000);
    } catch (_) {}
  });

  el.btnToggleExplorer.addEventListener('click', () => {
    el.editorBodySplit.classList.toggle('explorer-collapsed');
  });

  el.btnMaxEditor.addEventListener('click', () => {
    el.workspaceSplit.classList.toggle('max-left');
    el.workspaceSplit.classList.remove('max-right');
  });
  el.btnMaxOutput.addEventListener('click', () => {
    el.workspaceSplit.classList.toggle('max-right');
    el.workspaceSplit.classList.remove('max-left');
    setTimeout(() => { try { fitAddon.fit(); } catch (_) {} }, 30);
  });

  // Split Gutter Drag Resizer
  let gutterDragging = false;
  el.splitGutter.addEventListener('pointerdown', (e) => {
    gutterDragging = true;
    el.splitGutter.setPointerCapture(e.pointerId);
  });
  el.splitGutter.addEventListener('pointermove', (e) => {
    if (!gutterDragging) return;
    const rect = el.workspaceSplit.getBoundingClientRect();
    const pct = Math.max(25, Math.min(75, ((e.clientX - rect.left) / rect.width) * 100));
    el.workspaceSplit.style.gridTemplateColumns = `${pct}% 8px minmax(0, 1fr)`;
  });
  el.splitGutter.addEventListener('pointerup', () => {
    gutterDragging = false;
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

  // Global Drag-and-Drop
  let dragDepth = 0;
  window.addEventListener('dragenter', (e) => {
    e.preventDefault();
    dragDepth++;
    document.body.classList.add('studio-drag-active');
  });
  window.addEventListener('dragover', (e) => e.preventDefault());
  window.addEventListener('dragleave', () => {
    dragDepth = Math.max(0, dragDepth - 1);
    if (dragDepth === 0) document.body.classList.remove('studio-drag-active');
  });
  window.addEventListener('drop', async (e) => {
    e.preventDefault();
    dragDepth = 0;
    document.body.classList.remove('studio-drag-active');
    if (e.dataTransfer && e.dataTransfer.files && e.dataTransfer.files.length > 0) {
      await importUploadedFiles(e.dataTransfer.files);
    }
  });

  window.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') {
      el.examplesModal.classList.add('hidden');
      el.cc0Modal.classList.add('hidden');
    }
  });
  window.addEventListener('resize', () => {
    if (state.activeRightPanel === 'terminal') {
      try { fitAddon.fit(); } catch (_) {}
    }
  });
}

async function bootStudioUi() {
  wireUiEvents();

  // 1. Check `#v1=` shared URL workspace first
  if (location.hash && location.hash.length > 4) {
    try {
      const shared = await decodeWorkspaceFromHash(location.hash);
      if (shared && shared.files) {
        const proj = {
          id: `shared_${Date.now().toString(36)}`,
          name: shared.name || 'Shared PS2 Workspace',
          entry: shared.entry || 'main.cr',
          exampleId: null,
          mountedExtras: false,
          discConfig: { mediaType: 'auto', loose: false, release: false },
          textFiles: shared.files,
          binaryFiles: {},
        };
        await activateProject(proj);
        return;
      }
    } catch (_) {}
  }

  // 1.5 Check if launched locally via `citrine editor <project_dir>`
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
        const localProj = {
          id: lp.id || 'local_project',
          name: lp.name || 'Local PS2 Project',
          entry: lp.entry || 'main.cr',
          exampleId: null,
          mountedExtras: false,
          localDiskMounted: true,
          localRootPath: lp.root_path || '',
          discConfig: { mediaType: 'auto', loose: false, release: false },
          textFiles: Object.assign({}, lp.textFiles || {}),
          binaryFiles,
        };
        await activateProject(localProj);
        return;
      }
    }
  } catch (_) {
    // Static hosting (GitHub Pages / file bundle) — no `/api/local-project` endpoint
  }

  // 2. Restore previously active IndexedDB project or seed `01_hello_world`
  state.projects = await listProjects();
  const savedId = localStorage.getItem(ACTIVE_PROJECT_KEY);
  if (savedId) {
    const savedRec = await loadProjectRecord(savedId);
    if (savedRec) {
      await activateProject(savedRec);
      return;
    }
  }
  if (state.projects.length > 0) {
    await activateProject(state.projects[0]);
    return;
  }

  const defaultEx = CITRINE_EXAMPLES[0];
  await activateProject(createProjectFromExample(defaultEx));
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
    activeFile: state.activeFile,
    activeRightPanel: state.activeRightPanel,
    textFileNames: state.project ? Object.keys(state.project.textFiles).sort() : [],
    binaryFileNames: state.project ? Object.keys(state.project.binaryFiles).sort() : [],
    examplesCount: CITRINE_EXAMPLES.length,
    cc0Count: CITRINE_CC0_LIBRARY.length,
    lastIsoBytes: state.lastIsoResult ? state.lastIsoResult.iso_bytes : 0,
    lastIsoSectors: state.lastIsoResult ? state.lastIsoResult.total_sectors : 0,
    lastCompileOk: Boolean(inspectorCtrl.lastReport && inspectorCtrl.lastReport.ok),
  }),
  getEditorCode: () => editorView.state.doc.toString(),
  setEditorCode: (code) => {
    setEditorDocument(state.activeFile, code);
    if (state.project) {
      state.project.textFiles[state.activeFile] = code;
      scheduleAutosave();
    }
  },
  getProjectTextFile: (rel) => (state.project ? state.project.textFiles[rel] : undefined),
  getTerminalText: () => terminalLogRing,
  sendPtyInput: (txt) => pushPtyInput(txt),
  compile: () => compileCurrentWorkspace(),
  buildIso: (autoDl = false) => buildAndDownloadIso(autoDl),
  format: () => formatCurrentEditorFile(),
  runCli: (cmd) => runCitrineCliCommand(cmd),
  switchPanel: (p) => switchRightPanel(p),
  openFile: (rel) => openFileInStudio(rel),
  getCursorLine: () => editorView.state.doc.lineAt(editorView.state.selection.main.head).number,
  openDocs: async (scope = 'game', targetId = null) => {
    switchRightPanel('docs');
    await docsCtrl.refreshGameDocs(true);
    docsCtrl.setScope(scope, targetId);
  },
  refreshDocs: () => docsCtrl.refreshGameDocs(true),
  getDocsState: () => ({
    scope: docsCtrl.scope,
    selectedId: docsCtrl.selectedId,
    gameTypesCount: docsCtrl.gameDocs && docsCtrl.gameDocs.types ? docsCtrl.gameDocs.types.length : 0,
    gameTypeNames: docsCtrl.gameDocs && docsCtrl.gameDocs.types ? docsCtrl.gameDocs.types.map((t) => t.full_name) : [],
    gamePagesCount: docsCtrl.gameDocs && docsCtrl.gameDocs.pages ? docsCtrl.gameDocs.pages.length : 0,
    guidesCount: Number(document.getElementById('docs-cnt-guides')?.textContent || 0),
    apiCount: Number(document.getElementById('docs-cnt-api')?.textContent || 0),
    articleTitle: document.querySelector('#docs-article .docs-title')?.textContent || '',
  }),
};

bootStudioUi();
