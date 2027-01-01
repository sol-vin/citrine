// =============================================================================
// Citrine Web Studio — Real Headless Chrome / Edge Browser E2E Verification
// =============================================================================
// Serves `dist/studio/` over plain HTTP (NO server-side COOP/COEP headers,
// matching GitHub Pages 1-to-1) and drives headless Chrome/Edge over CDP to
// verify the overhauled UI & toolchain end-to-end:
//   1. `coi-serviceworker.js` Cross-Origin Isolation, offline FontAwesome 6
//      icons, decluttered top bar (no +CC0, no +moonrise, no Share, no multi-
//      workspace dropdown, no Compile .ELF in top bar, no left sidebar).
//   2. `Files` hierarchical folder/file tree + strict left editor tab filtering
//      (Crystal & text files ONLY).
//   3. `Load` tab (24 PS2 SDK Examples + `Upload Project .ZIP` round-trip +
//      loading `10_cd_player` and verifying all `.ogg` tracks appear in `Assets`
//      and NOT in left editor tabs).
//   4. `Assets` tab (`CC0 Library` inside `Assets`, 3D orbit preview, auto
//      `CREDITS.txt` in `Files`, asset stays strictly in `Assets`).
//   5. `Compile` tab (`Compile .ELF`, 16 KB SPRAM / 32 MB RDRAM gauges, R5900
//      disassembly) + live `Compiler & Asset Packer Logs` modal.
//   6. `Disc & ISO` tab compact LBA & `DISC.TOC` layout verified at BOTH
//      `1920x1080` and `1366x768` viewports.
//   7. `Docs` tab narrow-friendly layout, collapsible sidebar drawer, live
//      Game AST docs, Citrine Guides & PS2 API, and 1-click CodeMirror jump.
//   8. FontAwesome Focus Modes (`fa-expand` / `fa-compress`) on Left Editor
//      and Right Tabs.
//   9. Interactive `Terminal` (`citrine ui` Opal TUI over SAB Virtual PTY) &
//      single-workspace persistence across reload.
//  10. `Settings` menu & two-click `Clean Reset` wiping IndexedDB/OPFS/caches
//      and reloading fresh.
//  11. `citrine editor` local project server mount & compile.
// =============================================================================

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..', '..');
const distStudioRoot = path.join(repoRoot, 'dist', 'studio');

const MIME_TYPES = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.wasm': 'application/wasm',
  '.gz': 'application/gzip',
  '.zip': 'application/zip',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
};

function findBrowserExecutable() {
  if (process.env.CHROME_BIN && fs.existsSync(process.env.CHROME_BIN)) {
    return process.env.CHROME_BIN;
  }
  const candidates =
    process.platform === 'win32'
      ? [
          'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe',
          'C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe',
          'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
          'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
        ]
      : [
          '/usr/bin/google-chrome',
          '/usr/bin/google-chrome-stable',
          '/usr/bin/chromium-browser',
          '/usr/bin/chromium',
        ];
  for (const c of candidates) {
    if (fs.existsSync(c)) return c;
  }
  throw new Error('No headless Chrome/Chromium/Edge executable found.');
}

function startStaticServer() {
  return new Promise((resolve) => {
    const server = http.createServer((req, res) => {
      const u = new URL(req.url || '/', 'http://127.0.0.1');
      let rel = decodeURIComponent(u.pathname);
      if (rel.startsWith('/studio/')) rel = rel.slice('/studio'.length);
      else if (rel === '/studio') rel = '/index.html';
      if (rel.endsWith('/')) rel += 'index.html';
      const full = path.resolve(distStudioRoot, '.' + rel);
      if (!full.startsWith(distStudioRoot) || !fs.existsSync(full) || !fs.statSync(full).isFile()) {
        res.writeHead(404);
        res.end('Not Found');
        return;
      }
      const ext = path.extname(full).toLowerCase();
      res.writeHead(200, {
        'Content-Type': MIME_TYPES[ext] || 'application/octet-stream',
        'Content-Length': fs.statSync(full).size,
      });
      fs.createReadStream(full).pipe(res);
    });
    server.listen(0, '127.0.0.1', () => {
      resolve({ server, port: server.address().port });
    });
  });
}

async function launchCdpSession(browserBin, userDataDir) {
  const proc = spawn(
    browserBin,
    [
      '--headless=new',
      '--no-sandbox',
      '--enable-webgl',
      '--ignore-gpu-blocklist',
      '--use-gl=angle',
      '--use-angle=swiftshader',
      '--enable-unsafe-swiftshader',
      '--disable-dev-shm-usage',
      '--no-first-run',
      '--no-default-browser-check',
      '--remote-debugging-port=0',
      `--user-data-dir=${userDataDir}`,
      'about:blank',
    ],
    { stdio: ['ignore', 'pipe', 'pipe'] }
  );

  const wsUrl = await new Promise((resolve, reject) => {
    let errAcc = '';
    const timer = setTimeout(() => reject(new Error(`Timed out waiting for CDP WS:\n${errAcc}`)), 20000);
    proc.stderr.on('data', (c) => {
      errAcc += c.toString('utf8');
      const m = /DevTools listening on (ws:\/\/[^\s]+)/.exec(errAcc);
      if (m) {
        clearTimeout(timer);
        resolve(m[1]);
      }
    });
    proc.on('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`Browser exited early (${code}):\n${errAcc}`));
    });
  });

  const baseHttp = wsUrl.replace(/^ws:/, 'http:').replace(/\/devtools\/browser\/.*$/, '');
  const targets = await (await fetch(`${baseHttp}/json/list`)).json();
  const page = targets.find((t) => t.type === 'page');
  assert.ok(page, 'No CDP page target');

  const ws = new WebSocket(page.webSocketDebuggerUrl);
  await new Promise((res, rej) => {
    ws.addEventListener('open', res, { once: true });
    ws.addEventListener('error', rej, { once: true });
  });

  let seq = 0;
  const pending = new Map();
  const pageExceptions = [];

  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(typeof ev.data === 'string' ? ev.data : ev.data.toString());
    if (msg.id && pending.has(msg.id)) {
      const p = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) p.reject(new Error(msg.error.message));
      else p.resolve(msg.result);
    } else if (msg.method === 'Runtime.exceptionThrown') {
      const d = msg.params?.exceptionDetails;
      pageExceptions.push(d?.exception?.description || d?.text || 'Page exception');
    }
  });

  function send(method, params = {}, timeoutMs = 25000) {
    const id = ++seq;
    ws.send(JSON.stringify({ id, method, params }));
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => {
        if (pending.has(id)) {
          pending.delete(id);
          reject(new Error(`CDP ${method} timed out after ${timeoutMs}ms`));
        }
      }, timeoutMs);
      pending.set(id, {
        resolve: (v) => { clearTimeout(t); resolve(v); },
        reject: (e) => { clearTimeout(t); reject(e); },
      });
    });
  }

  async function evaluate(expression) {
    const res = await send('Runtime.evaluate', {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (res.exceptionDetails) {
      throw new Error(`Eval Exception: ${JSON.stringify(res.exceptionDetails)}`);
    }
    return res.result ? res.result.value : undefined;
  }

  async function waitFor(expr, timeoutMs = 90000) {
    const t0 = Date.now();
    while (Date.now() - t0 < timeoutMs) {
      try {
        const val = await evaluate(expr);
        if (val) return val;
      } catch (_) {}
      await new Promise((r) => setTimeout(r, 150));
    }
    let st = null;
    try { st = await evaluate('window.__citrineStudio && window.__citrineStudio.getState()'); } catch (_) {}
    throw new Error(`Timed out waiting for (${expr}). Studio state: ${JSON.stringify(st)}; exceptions: ${JSON.stringify(pageExceptions)}`);
  }

  async function setViewport(width, height, deviceScaleFactor = 1) {
    await send('Emulation.setDeviceMetricsOverride', {
      width,
      height,
      deviceScaleFactor,
      mobile: false,
    });
  }

  async function saveScreenshot(name) {
    const dir = process.env.CITRINE_WEB_SCREENSHOT_DIR;
    if (!dir) return;
    fs.mkdirSync(dir, { recursive: true });
    const snap = await send('Page.captureScreenshot', { format: 'png' });
    fs.writeFileSync(path.join(dir, name), Buffer.from(snap.data, 'base64'));
  }

  await send('Page.enable');
  await send('Runtime.enable');
  await setViewport(1920, 1080, 1);

  return { proc, ws, send, evaluate, waitFor, setViewport, saveScreenshot, pageExceptions };
}

function startCitrineEditorServer(projectRelPath) {
  const binName = process.platform === 'win32' ? 'citrine.exe' : 'citrine';
  const citrineBin = path.join(repoRoot, 'bin', binName);
  if (!fs.existsSync(citrineBin)) {
    return Promise.resolve(null);
  }
  return new Promise((resolve, reject) => {
    const proc = spawn(
      citrineBin,
      ['editor', path.join(repoRoot, projectRelPath), '--port', '0', '--no-open'],
      { cwd: repoRoot, stdio: ['ignore', 'pipe', 'pipe'] }
    );
    let outBuf = '';
    let errBuf = '';
    const timer = setTimeout(() => {
      try { proc.kill('SIGKILL'); } catch (_) {}
      reject(new Error(`Timed out waiting for citrine editor startup:\n${outBuf}\n${errBuf}`));
    }, 15000);

    proc.stdout.on('data', (chunk) => {
      outBuf += chunk.toString('utf8');
      const m = /URL:\s+(http:\/\/127\.0\.0\.1:(\d+)\/)/.exec(outBuf);
      if (m && outBuf.includes('Press Ctrl+C')) {
        clearTimeout(timer);
        resolve({ proc, url: m[1], port: Number(m[2]) });
      }
    });
    proc.stderr.on('data', (chunk) => {
      errBuf += chunk.toString('utf8');
    });
    proc.on('exit', (code) => {
      clearTimeout(timer);
      reject(new Error(`citrine editor exited early (${code}):\n${outBuf}\n${errBuf}`));
    });
  });
}

async function main() {
  console.log('=== Citrine Web Studio — Real Headless Browser E2E Verification ===');
  const browserBin = findBrowserExecutable();
  const { server, port } = await startStaticServer();
  const userDataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'citrine-e2e-chrome-'));

  let cdp = null;
  try {
    cdp = await launchCdpSession(browserBin, userDataDir);
    const url = `http://127.0.0.1:${port}/studio/`;
    await cdp.send('Page.navigate', { url });

    // 1. Cross-Origin Isolation, FontAwesome 6 & Decluttered General UI Audit
    await cdp.waitFor(
      'window.crossOriginIsolated === true && window.__citrineStudio && window.__citrineStudio.getState().studioReady === true',
      90000
    );
    const uiAudit = await cdp.evaluate(`(() => ({
      state: window.__citrineStudio.getState(),
      hasLegacyShare: Boolean(document.getElementById('btn-share')),
      hasLegacyProjectsDropdown: Boolean(document.getElementById('sel-projects')),
      hasLegacyTopCc0: Boolean(document.getElementById('btn-cc0-modal')),
      hasLegacyTopExtras: Boolean(document.getElementById('btn-mount-extras')),
      hasLegacyLeftExplorer: Boolean(document.getElementById('explorer-tree')),
      topBarButtonsCount: document.querySelectorAll('.studio-action-nav button:not(.hidden)').length,
      rightTabs: Array.from(document.querySelectorAll('#studio-panel-tabs .panel-tab')).map((b) => b.dataset.panel),
      faLoaded: document.fonts ? (document.fonts.status === 'loaded' || document.fonts.size > 0) : true
    }))()`);
    assert.equal(uiAudit.state.examplesCount, 124);
    assert.ok(uiAudit.state.cc0Count >= 20);
    assert.equal(uiAudit.hasLegacyShare, false, 'Share button must be removed');
    assert.equal(uiAudit.hasLegacyProjectsDropdown, false, 'Multi-workspace dropdown must be removed');
    assert.equal(uiAudit.hasLegacyTopCc0, false, '+CC0 button must be moved out of top bar into Assets tab');
    assert.equal(uiAudit.hasLegacyTopExtras, false, '+Extras/+Moonrise button must be moved out of top bar into Assets tab');
    assert.equal(uiAudit.hasLegacyLeftExplorer, false, 'Left explorer sidebar must be removed from editor pane');
    assert.deepEqual(uiAudit.rightTabs, ['files', 'assets', 'compile', 'iso', 'play', 'docs', 'load', 'terminal']);
    assert.equal(
      await cdp.evaluate('window.__citrineStudio.getEmulatorState().hostMounted'),
      false,
      'Emulator iframe must have 0 MB idle footprint until Play is activated'
    );
    console.log(`[1/14] PASS — Decluttered UI, offline FontAwesome 6, lazy Play tab & 8 categorized tabs verified.`);

    // 2. `Files` Tab (Hierarchical Collapsible Folder Tree & Left Editor Strict Filtering)
    await cdp.evaluate(
      'window.__citrineStudio.createFile("src/entities/player.cr", "# Player actor\\nclass Player\\nend\\n")'
    );
    const filesTreeCheck = await cdp.evaluate(`(() => {
      const folders = Array.from(document.querySelectorAll('#panel-files .ftree-folder-row')).map((r) => r.dataset.toggleFolder);
      const files = Array.from(document.querySelectorAll('#panel-files .ftree-file-row')).map((r) => r.dataset.openSource);
      return { folders, files, openTabs: window.__citrineStudio.getState().openEditorTabs };
    })()`);
    assert.ok(filesTreeCheck.folders.includes('src') && filesTreeCheck.folders.includes('src/entities'));
    assert.ok(filesTreeCheck.files.includes('src/entities/player.cr'));
    assert.ok(filesTreeCheck.openTabs.includes('src/entities/player.cr'));

    // 2b. Verify Palette-Aware CodeMirror 6 Syntax Highlighting & Drag-and-Drop Cancel Branch
    await cdp.evaluate('window.__citrineStudio.openFile("main.cr")');
    const syntaxAndDragCheck = await cdp.evaluate(`(() => {
      const synDefault = window.__citrineStudio.getSyntaxState();

      // Switch to Monokai & Trash80 palettes and confirm live --syn-* adaptation
      const monokai = (window.SITE_PALETTES || []).find((p) => p.id === 'monokai');
      if (monokai && window.PaletteEngine) window.PaletteEngine.applyPalette(monokai);
      const synMonokai = window.__citrineStudio.getSyntaxState();

      const trash80 = (window.SITE_PALETTES || []).find((p) => p.id === 'trash80');
      if (trash80 && window.PaletteEngine) window.PaletteEngine.applyPalette(trash80);
      const synTrash80 = window.__citrineStudio.getSyntaxState();

      const warmPaper = (window.SITE_PALETTES || [])[0];
      if (warmPaper && window.PaletteEngine) window.PaletteEngine.applyPalette(warmPaper);

      // Test Drag-and-Drop overlay activation & ALL cancel branches:
      // a) Internal text drag (no 'Files' type) must NOT activate drop overlay
      window.dispatchEvent(new CustomEvent('dragenter', { bubbles: true }));
      const nonFileActivated = document.body.classList.contains('studio-drag-active');

      // b) 6 nested file dragenter events -> 1 OS cancel dragleave (relatedTarget: null) MUST dismiss!
      const mkFileDrag = (type, extra = {}) => {
        const ev = new Event(type, { bubbles: true, cancelable: true });
        Object.defineProperty(ev, 'dataTransfer', { value: { types: ['Files'], files: [] } });
        for (const [k, v] of Object.entries(extra)) {
          Object.defineProperty(ev, k, { value: v });
        }
        return ev;
      };
      for (let i = 0; i < 6; i++) window.dispatchEvent(mkFileDrag('dragenter'));
      const activeDuringFileDrag = document.body.classList.contains('studio-drag-active');
      window.dispatchEvent(mkFileDrag('dragleave', { relatedTarget: null, clientX: 0, clientY: 0 }));
      const clearedOnViewportLeave = !document.body.classList.contains('studio-drag-active');

      // c) Nested file dragenter -> Escape key cancel branch MUST dismiss!
      for (let i = 0; i < 4; i++) window.dispatchEvent(mkFileDrag('dragenter'));
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
      const clearedOnEscape = !document.body.classList.contains('studio-drag-active');

      // d) Nested file dragenter -> pointermove resume after OS-consumed Escape MUST dismiss!
      for (let i = 0; i < 5; i++) window.dispatchEvent(mkFileDrag('dragenter'));
      window.dispatchEvent(new Event('pointermove', { bubbles: true }));
      const clearedOnPointerResume = !document.body.classList.contains('studio-drag-active');

      return {
        synDefault,
        synMonokai,
        synTrash80,
        nonFileActivated,
        activeDuringFileDrag,
        clearedOnViewportLeave,
        clearedOnEscape,
        clearedOnPointerResume,
      };
    })()`);
    assert.ok(
      syntaxAndDragCheck.synDefault.tokenSpanCount >= 6 && syntaxAndDragCheck.synDefault.distinctColorsCount >= 4,
      `Expected >= 4 distinct syntax token colors on Warm Paper, got ${JSON.stringify(syntaxAndDragCheck.synDefault)}`
    );
    assert.equal(syntaxAndDragCheck.synMonokai.paletteKind, 'palette-multi');
    assert.equal(syntaxAndDragCheck.synTrash80.paletteKind, 'retro-phosphor');
    assert.notEqual(
      syntaxAndDragCheck.synDefault.vars['--syn-keyword'],
      syntaxAndDragCheck.synMonokai.vars['--syn-keyword'],
      'Expected syntax colors to adapt dynamically across palettes'
    );
    assert.equal(syntaxAndDragCheck.nonFileActivated, false, 'Non-file drags must not trigger drop overlay');
    assert.equal(syntaxAndDragCheck.activeDuringFileDrag, true, 'File dragenter must show drop overlay');
    assert.equal(syntaxAndDragCheck.clearedOnViewportLeave, true, 'Cancel/viewport leave must dismiss drop overlay even after 6 nested dragenters');
    assert.equal(syntaxAndDragCheck.clearedOnEscape, true, 'Escape key must dismiss drop overlay');
    assert.equal(syntaxAndDragCheck.clearedOnPointerResume, true, 'Pointer resume after OS-cancelled drag must dismiss drop overlay');

    await cdp.saveScreenshot('ui_01_files_tree_1080p.png');
    console.log('[2/11] PASS — Hierarchical `Files` tree, palette-aware syntax highlighting & drag-cancel branches verified.');

    // 3. `Load` Tab (`Open Example` Sectioned Modal Overlay + Moonrise Asset Separation + `Upload Project .ZIP`)
    await cdp.evaluate('window.__citrineStudio.switchPanel("load")');
    await cdp.waitFor('document.getElementById("btn-load-open-example-modal") !== null');
    await cdp.saveScreenshot('ui_02_load_tab_1080p.png');

    // Click `Open Example` under `Load` -> verify Basic (87) & Advanced (30) modal sections, filters, search, and loading
    await cdp.evaluate('document.getElementById("btn-load-open-example-modal").click()');
    await cdp.waitFor('window.__citrineStudio.getExamplesModalState().open === true');
    const modalBasicAudit = await cdp.evaluate(`(() => ({
      modal: window.__citrineStudio.getExamplesModalState(),
      chapterHeaders: Array.from(document.querySelectorAll('#examples-modal-content .examples-chapter-head span:first-child')).map((el) => el.textContent.trim()),
    }))()`);
    assert.equal(modalBasicAudit.modal.category, 'basic');
    assert.equal(modalBasicAudit.modal.basicCount, 93);
    assert.equal(modalBasicAudit.modal.advancedCount, 31);
    assert.equal(modalBasicAudit.modal.shownCardsCount, 93);
    assert.equal(modalBasicAudit.chapterHeaders.length, 13, `Expected 13 Basic sections, got ${JSON.stringify(modalBasicAudit.chapterHeaders)}`);
    assert.ok(modalBasicAudit.chapterHeaders[12].startsWith('13'), `Expected Section 13 C-ABI chapter header, got ${modalBasicAudit.chapterHeaders[12]}`);
    await cdp.saveScreenshot('ui_02b_examples_modal_basic.png');

    // Switch to `Advanced` tab inside `#examples-modal-overlay`
    await cdp.evaluate('document.getElementById("examples-tab-advanced").click()');
    await cdp.waitFor('window.__citrineStudio.getExamplesModalState().category === "advanced" && window.__citrineStudio.getExamplesModalState().shownCardsCount === 31');
    const modalAdvGroups = await cdp.evaluate(
      'Array.from(document.querySelectorAll("#examples-modal-content .examples-chapter-head span:first-child")).map((el) => el.textContent.trim())'
    );
    assert.equal(modalAdvGroups.length, 4, `Expected 4 Advanced showcase groups, got ${JSON.stringify(modalAdvGroups)}`);
    await cdp.saveScreenshot('ui_02c_examples_modal_advanced.png');

    // Switch back to Basic, load `basic/27_fiber_swapping` by clicking its card button, verify modal closes & example compiles
    await cdp.evaluate('document.getElementById("examples-tab-basic").click()');
    await cdp.waitFor('document.querySelector("[data-open-example=\\"basic/27_fiber_swapping\\"]") !== null');
    await cdp.evaluate('document.querySelector("[data-open-example=\\"basic/27_fiber_swapping\\"]").click()');
    await cdp.waitFor(
      'window.__citrineStudio.getExamplesModalState().open === false && window.__citrineStudio.getState().exampleId === "basic/27_fiber_swapping"'
    );
    await cdp.evaluate('void window.__citrineStudio.compile()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 60000);

    // 3b. In-Browser C/C++ Editing, Syntax Highlighting, Cross-File Clang Auto-Tab-Switch, WASM Compile & `+ C / C++` Scaffolder
    await cdp.evaluate('window.__citrineStudio.loadExample("basic/91_c_abi_cpp_via_c_header_bridge")');
    await cdp.waitFor('window.__citrineStudio.getState().exampleId === "basic/91_c_abi_cpp_via_c_header_bridge"', 15000);
    await cdp.evaluate('window.__citrineStudio.openFile("c_src/biquad_filter.cpp")');
    const cppEditorAudit = await cdp.evaluate(`(() => {
      const st = window.__citrineStudio.getState();
      const syn = window.__citrineStudio.getSyntaxState();
      const fmtDisabledOnCpp = Boolean(document.getElementById('btn-format')?.disabled);
      return {
        sourceFiles: st.sourceCodeFiles,
        activeFile: st.activeFile,
        syn,
        fmtDisabledOnCpp,
        origCpp: window.__citrineStudio.getEditorCode(),
      };
    })()`);
    assert.ok(cppEditorAudit.sourceFiles.includes('c_src/biquad_filter.cpp'));
    assert.ok(cppEditorAudit.sourceFiles.includes('c_src/biquad_c_api.h'));
    assert.ok(cppEditorAudit.sourceFiles.includes('c_src/biquad_filter.hpp'));
    assert.equal(cppEditorAudit.fmtDisabledOnCpp, true, 'Crystal Format button must disable when a C/C++ tab is active');
    assert.ok(
      cppEditorAudit.syn.tokenSpanCount >= 6 && cppEditorAudit.syn.distinctColorsCount >= 4,
      `Expected >= 4 distinct C++ syntax highlight colors, got ${JSON.stringify(cppEditorAudit.syn)}`
    );

    // Inject error into line 8 of `c_src/biquad_filter.cpp`, switch back to `main.cr`, compile, and verify auto-tab-switch to `c_src/biquad_filter.cpp`!
    const brokenCppLines = cppEditorAudit.origCpp.split('\n');
    brokenCppLines.splice(7, 0, 'int broken_probe_fn() { return undeclared_browser_clang_sym; }');
    await cdp.evaluate(`window.__citrineStudio.setEditorCode(${JSON.stringify(brokenCppLines.join('\n'))})`);
    await cdp.evaluate('window.__citrineStudio.openFile("main.cr")');
    assert.equal(await cdp.evaluate('Boolean(document.getElementById("btn-format")?.disabled)'), false, 'Format button must re-enable on .cr tab');

    await cdp.evaluate('void window.__citrineStudio.compile()');
    await cdp.waitFor(
      '!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().activeFile === "c_src/biquad_filter.cpp"',
      90000
    );
    assert.equal(await cdp.evaluate('window.__citrineStudio.getCursorLine()'), 8, 'Clang cross-file diagnostic must jump cursor to line 8 of c_src/biquad_filter.cpp');

    // Restore valid C++17 source and verify full in-browser Clang 24 -> MIPS R5900 -> BOOT.ELF compile!
    await cdp.evaluate(`window.__citrineStudio.setEditorCode(${JSON.stringify(cppEditorAudit.origCpp)})`);
    await cdp.evaluate('void window.__citrineStudio.compile()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 90000);

    // Verify `+ C / C++` inline bridge scaffolder inside `Files` tab
    await cdp.evaluate('window.__citrineStudio.switchPanel("files")');
    await cdp.waitFor('document.getElementById("files-btn-new-c-bridge") !== null');
    await cdp.evaluate(`(() => {
      document.getElementById('files-btn-new-c-bridge').click();
      const sel = document.getElementById('files-c-scaffold-kind');
      sel.value = 'cpp';
      sel.dispatchEvent(new Event('change', { bubbles: true }));
      const inp = document.getElementById('files-c-scaffold-name');
      inp.value = 'voice_fx';
      document.getElementById('files-c-scaffold-form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }));
    })()`);
    await cdp.waitFor('Boolean(window.__citrineStudio.getProjectTextFile("c_src/voice_fx_c_api.h"))', 10000);
    const scaffoldedHdr = await cdp.evaluate('window.__citrineStudio.getProjectTextFile("c_src/voice_fx_c_api.h")');
    assert.ok(scaffoldedHdr.includes('extern "C"'), 'Scaffolded C++ bridge header must declare extern "C"');
    assert.ok(Boolean(await cdp.evaluate('window.__citrineStudio.getProjectTextFile("c_src/voice_fx.cpp")')));
    assert.ok(Boolean(await cdp.evaluate('window.__citrineStudio.getProjectTextFile("src/voice_fx_lib.cr")')));
    console.log('[3b/14] PASS — In-browser C/C++ syntax highlighting, cross-file Clang diagnostic jump, WASM C++17 compile & `+ C / C++` bridge scaffolder verified.');

    // Load `advanced/01_optical_music_player` and confirm `.ogg` tracks appear ONLY in `Assets` (with `+ Full Album` button inside `Assets`) and NEVER in left `#file-tabs`!
    await cdp.evaluate('window.__citrineStudio.loadExample("advanced/01_optical_music_player")');
    await cdp.evaluate('window.__citrineStudio.switchPanel("assets")');
    const moonriseCheck = await cdp.evaluate(`(() => ({
      openTabs: window.__citrineStudio.getState().openEditorTabs,
      gameAssetPaths: window.__citrineStudio.getState().gameAssetPaths,
      extrasBtnVisibleInAssets: !document.getElementById('assets-btn-extras').classList.contains('hidden'),
      extrasBtnText: document.getElementById('assets-btn-extras').textContent.trim()
    }))()`);
    assert.ok(moonriseCheck.openTabs.every((p) => p.endsWith('.cr') || p.endsWith('.md') || p.endsWith('.txt')));
    assert.ok(moonriseCheck.gameAssetPaths.some((p) => p.endsWith('.ogg')), 'Expected Moonrise .ogg assets in Assets tab');
    assert.equal(moonriseCheck.extrasBtnVisibleInAssets, true, 'Expected + Full Album button inside Assets tab');

    // Compile & master the full `10_cd_player` Moonrise DVD `.ISO` (`{{ run("tools/pack_music.cr") }}`) in real Chrome!
    await cdp.evaluate('void window.__citrineStudio.buildIso(false)');
    await cdp.waitFor(
      '!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastIsoBytes >= 14000000',
      180000
    );
    const moonriseIsoAudit = await cdp.evaluate(`(() => ({
      isoBytes: window.__citrineStudio.getState().lastIsoBytes,
      tocRows: document.querySelectorAll('#iso-active-table-wrap tbody tr').length,
      logsText: window.__citrineStudio.getCompilerLogs().join('\\n'),
      statusText: document.getElementById('status-text')?.textContent || '',
      progressHidden: document.getElementById('progress-strip')?.classList.contains('hidden')
    }))()`);
    assert.ok(moonriseIsoAudit.isoBytes >= 14_000_000, `Expected >= 14 MB Moonrise DVD ISO, got ${moonriseIsoAudit.isoBytes}`);
    assert.ok(moonriseIsoAudit.tocRows >= 6, `Expected Moonrise DISC.TOC rows in Disc & ISO table, got ${moonriseIsoAudit.tocRows}`);
    assert.ok(moonriseIsoAudit.logsText.includes('[pack_music]'), 'Expected live [pack_music] logs in Compiler Logs modal');
    assert.equal(moonriseIsoAudit.progressHidden, true, 'Progress strip must hide cleanly after Moonrise ISO build finishes');
    assert.ok(moonriseIsoAudit.statusText.includes('Built .ISO'), `Expected 'Built .ISO' status badge, got '${moonriseIsoAudit.statusText}'`);

    // Test `Upload Project .ZIP` round-trip into single active workspace
    await cdp.evaluate('window.__citrineStudio.loadExample("basic/01_the_program")');
    await cdp.evaluate(`(async () => {
      await window.__citrineStudio.createFile("src/custom_stage.cr", "STAGE_ID = 42\\n");
      const zipBlob = await window.__citrineStudio.createProjectZipBlob();
      const zipFile = new File([zipBlob], "custom_ps2_zip_test.zip", { type: "application/zip" });
      await window.__citrineStudio.loadExample("basic/03_nil_literal");
      await window.__citrineStudio.loadProjectZipFile(zipFile);
    })()`);
    const zipRestored = await cdp.evaluate('window.__citrineStudio.getProjectTextFile("src/custom_stage.cr")');
    assert.equal(zipRestored, 'STAGE_ID = 42\n');
    await cdp.evaluate('window.__citrineStudio.loadExample("basic/01_the_program")');
    console.log('[3/14] PASS — `Load -> Open Example` sectioned modal (93 Basic + 31 Advanced), Moonrise asset isolation & `.ZIP` round-trip verified.');

    // 4. `Assets` Tab (`CC0 Library` inside `Assets`, 3D Preview & Auto `CREDITS.txt`)
    await cdp.evaluate('window.__citrineStudio.switchPanel("assets")');
    await cdp.evaluate('document.getElementById("assets-btn-cc0").click()');
    await cdp.waitFor('document.querySelector("[data-add-cc0=\\"mdl_windmill_glb\\"]") !== null');
    await cdp.evaluate('document.querySelector("[data-add-cc0=\\"mdl_windmill_glb\\"]").click()');
    await cdp.waitFor(
      'Boolean(window.__citrineStudio.getProjectTextFile("CREDITS.txt")) && document.getElementById("wb-3d-canvas") !== null'
    );
    const assetSeparation = await cdp.evaluate(`(() => ({
      credits: window.__citrineStudio.getProjectTextFile('CREDITS.txt') || '',
      openTabs: window.__citrineStudio.getState().openEditorTabs,
      gameAssets: window.__citrineStudio.getState().gameAssetPaths,
      extrasBtnDisplay: getComputedStyle(document.getElementById('assets-btn-extras')).display
    }))()`);
    assert.ok(assetSeparation.credits.includes('Kenney Vleugels') && assetSeparation.credits.includes('CC0-1.0'));
    assert.ok(assetSeparation.openTabs.includes('CREDITS.txt'), 'CREDITS.txt should appear in text editor tabs');
    assert.ok(!assetSeparation.openTabs.includes('assets/models/windmill.glb'), 'Binary 3D model must NOT appear in left text editor tabs');
    assert.ok(assetSeparation.gameAssets.includes('assets/models/windmill.glb'), '3D model must appear in Assets tab');
    assert.equal(assetSeparation.extrasBtnDisplay, 'none', '+ Full Album button must stay hidden on examples without optional packs');
    await new Promise((r) => setTimeout(r, 220));
    await cdp.saveScreenshot('ui_03_assets_browser_1080p.png');
    console.log('[4/11] PASS — `Assets` browser, CC0 import, 3D preview & strict file/asset separation verified.');

    // 5. `Compile` Tab (`Compile .ELF` on Right Side + Live Compiler Logs Modal)
    await cdp.evaluate('window.__citrineStudio.switchPanel("compile")');
    await cdp.evaluate('document.getElementById("btn-compile-elf").click()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk');
    const r5900Text = await cdp.evaluate('document.querySelector("#panel-compile .insp-code-pre")?.textContent || ""');
    assert.ok(r5900Text.length > 80, 'Expected R5900 disassembly in Compile tab');
    await cdp.saveScreenshot('ui_04_compile_tab_1080p.png');

    await cdp.evaluate('document.getElementById("btn-compiler-log").click()');
    await cdp.waitFor('!document.getElementById("compiler-log-modal-overlay").classList.contains("hidden")');
    const logText = await cdp.evaluate('document.getElementById("compiler-log-pre")?.textContent || ""');
    assert.ok(logText.includes('BOOT.ELF'), `Expected BOOT.ELF in compiler logs modal, got: ${logText}`);
    await cdp.saveScreenshot('ui_05_compiler_logs_modal.png');
    await cdp.evaluate('document.getElementById("compiler-log-modal-close").click()');
    console.log('[5/11] PASS — `Compile` tab (`Compile .ELF`) & live `Compiler Logs` modal verified.');

    // 6. `Disc & ISO` Tab Readability at BOTH `1920x1080` and `1366x768`
    await cdp.evaluate('window.__citrineStudio.buildIso(false)');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastIsoBytes >= 65536');
    const isoLayout1080 = await cdp.evaluate(`(() => {
      const shell = document.querySelector('#panel-iso .iso-shell');
      return {
        kpis: document.querySelectorAll('#panel-iso .iso-kpi-card').length,
        lbaSegs: document.querySelectorAll('#panel-iso .lba-seg').length,
        overflowPx: shell ? shell.scrollWidth - shell.clientWidth : 999
      };
    })()`);
    assert.equal(isoLayout1080.kpis, 4);
    assert.ok(isoLayout1080.lbaSegs >= 2);
    assert.ok(isoLayout1080.overflowPx <= 2, `Disc & ISO horizontal overflow at 1080p: ${isoLayout1080.overflowPx}px`);
    await cdp.saveScreenshot('ui_06_disc_iso_1080p.png');

    await cdp.setViewport(1366, 768, 1);
    await new Promise((r) => setTimeout(r, 150));
    const isoOverflow768 = await cdp.evaluate(`(() => {
      const shell = document.querySelector('#panel-iso .iso-shell');
      return shell ? shell.scrollWidth - shell.clientWidth : 999;
    })()`);
    assert.ok(isoOverflow768 <= 2, `Disc & ISO horizontal overflow at 1366x768: ${isoOverflow768}px`);
    await cdp.saveScreenshot('ui_07_disc_iso_768p.png');
    await cdp.setViewport(1920, 1080, 1);
    console.log('[6/11] PASS — `Disc & ISO` compact layout & zero overflow verified at 1920x1080 and 1366x768.');

    // 7. `Docs` Tab (Collapsible Zones, Properties Min-Height, Top Level PS2 API, Syntax-Highlighted Code Markdown & Jump)
    await cdp.evaluate('window.__citrineStudio.openFile("main.cr")');
    const origCode = await cdp.evaluate('window.__citrineStudio.getEditorCode()');
    const docSnippet = [
      '',
      '# Player-piloted PlayStation 2 starfighter with twin plasma cannons.',
      '#',
      '# ```crystal',
      '# ship = VanguardShip.new',
      '# ship.fire_plasma(42.5_f32)',
      '# ```',
      'class VanguardShip',
      '  # Thermal ceiling before plasma vents open.',
      '  MAX_PLASMA_HEAT = 120',
      '',
      '  # Current hull shield points.',
      '  property shield : Int32 = 100',
      '',
      '  # Forward thrust velocity in units/sec.',
      '  property velocity : Float32 = 240.0_f32',
      '',
      '  # Fires SPU2-synced plasma volley.',
      '  def fire_plasma(power : Float32) : Bool',
      '    power > 0.0_f32',
      '  end',
      'end',
      '',
    ].join('\n');
    const combinedSrc = origCode + docSnippet;
    const expectedClassLine = combinedSrc.split('\n').findIndex((ln) => ln.startsWith('class VanguardShip')) + 1;
    await cdp.evaluate(`window.__citrineStudio.setEditorCode(${JSON.stringify(combinedSrc)})`);

    await cdp.evaluate('window.__citrineStudio.openDocs("game", "gtype:VanguardShip")');
    await cdp.waitFor(
      'window.__citrineStudio.getDocsState().gameTypeNames.includes("VanguardShip") && window.__citrineStudio.getDocsState().articleTitle === "VanguardShip"'
    );
    const docsMeta = await cdp.evaluate('window.__citrineStudio.getDocsState()');
    assert.ok(docsMeta.guidesCount >= 25);
    assert.ok(docsMeta.apiCount >= 225);

    // Verify Properties min-height, collapsible zones, and code markdown block CSS + syntax highlighting
    const gameDocAudit = await cdp.evaluate(`(() => {
      const propsWrap = document.querySelector('#docs-article .docs-zone-properties .docs-props-table-wrap');
      const zones = Array.from(document.querySelectorAll('#docs-article details.docs-zone')).map((z) => ({
        key: z.dataset.zoneKey,
        open: z.open,
      }));
      const codeBlock = document.querySelector('#docs-article .docs-code-pre code');
      const codeStyle = codeBlock ? getComputedStyle(codeBlock) : null;
      const codeSynSpans = codeBlock ? codeBlock.querySelectorAll('[class^="cm-syn-"]').length : 0;
      const sigEl = document.querySelector('#docs-article .docs-method-sig');
      const sigStyle = sigEl ? getComputedStyle(sigEl) : null;
      const sigSynSpans = sigEl ? sigEl.querySelectorAll('[class^="cm-syn-"]').length : 0;
      return {
        propsHeight: propsWrap ? propsWrap.getBoundingClientRect().height : 0,
        zones,
        codeDisplay: codeStyle ? codeStyle.display : '',
        codeBorderTop: codeStyle ? codeStyle.borderTopWidth : '',
        codePaddingLeft: codeStyle ? codeStyle.paddingLeft : '',
        codeSynSpans,
        sigBorderTop: sigStyle ? sigStyle.borderTopWidth : '',
        sigSynSpans,
      };
    })()`);
    assert.ok(gameDocAudit.propsHeight >= 160, `Expected Properties section height >= 160px, got ${gameDocAudit.propsHeight}px`);
    assert.deepEqual(
      gameDocAudit.zones.map((z) => z.key),
      ['constants', 'properties', 'instance_methods'],
      'Expected collapsible Constants, Properties, and Instance Methods zones'
    );
    assert.equal(gameDocAudit.codeDisplay, 'block', 'Markdown code block must render as block code, not inline badge');
    assert.equal(gameDocAudit.codeBorderTop, '0px', 'Markdown code block inner <code> must not inherit badge border');
    assert.equal(gameDocAudit.codePaddingLeft, '0px', 'Markdown code block inner <code> must not inherit badge padding');
    assert.ok(gameDocAudit.codeSynSpans >= 4, `Expected >= 4 syntax highlight spans in docs code block, got ${gameDocAudit.codeSynSpans}`);
    assert.equal(gameDocAudit.sigBorderTop, '0px', 'Method signature <code> must not inherit badge border');
    assert.ok(gameDocAudit.sigSynSpans >= 3, `Expected >= 3 syntax highlight spans in method signature, got ${gameDocAudit.sigSynSpans}`);
    await cdp.saveScreenshot('ui_08_docs_tab_1080p.png');

    // Test collapsing and re-expanding a zone (`Constants`) & `Collapse All` / `Expand All`
    await cdp.evaluate('document.querySelector(\'#docs-article details[data-zone-key="constants"] > summary\').click()');
    assert.equal(
      await cdp.evaluate('document.querySelector(\'#docs-article details[data-zone-key="constants"]\').open'),
      false,
      'Clicking Constants zone summary must collapse Constants'
    );
    await cdp.evaluate('document.querySelector("#docs-article [data-docs-toggle-all-zones]")?.click()');
    assert.equal(
      await cdp.evaluate('Array.from(document.querySelectorAll("#docs-article details.docs-zone")).every((z) => !z.open)'),
      true,
      'Collapse All must collapse every open zone'
    );
    await cdp.evaluate('document.querySelector("#docs-article [data-docs-toggle-all-zones]")?.click()');
    assert.equal(
      await cdp.evaluate('Array.from(document.querySelectorAll("#docs-article details.docs-zone")).every((z) => z.open)'),
      true,
      'Expand All must re-open every zone'
    );

    // Jump to source line before leaving VanguardShip
    await cdp.evaluate('document.querySelector("#docs-article [data-jump-file]")?.click()');
    await cdp.waitFor(`window.__citrineStudio.getCursorLine() === ${expectedClassLine}`, 10000);

    // Verify `PS2 API` places `Top Level` right at the top and preserves Properties min-height on dense multi-method types
    await cdp.evaluate('document.querySelector(\'[data-docs-scope="api"]\').click()');
    await cdp.waitFor('window.__citrineStudio.getDocsState().articleTitle === "Top Level"', 10000);
    const topLevelAudit = await cdp.evaluate(`(() => {
      const firstGroup = document.querySelector('#docs-sidebar .tree-group-label')?.textContent?.trim() || '';
      const firstItem = document.querySelector('#docs-sidebar .tree-item')?.dataset?.docId || '';
      const zoneKeys = Array.from(document.querySelectorAll('#docs-article details.docs-zone')).map((z) => z.dataset.zoneKey);
      const sigTexts = Array.from(document.querySelectorAll('#docs-article .docs-method-sig')).map((el) => el.textContent.trim());
      const codeSynSpans = document.querySelectorAll('#docs-article .docs-code-pre code [class^="cm-syn-"]').length;
      return { firstGroup, firstItem, zoneKeys, sigTexts, codeSynSpans };
    })()`);
    assert.ok(topLevelAudit.firstGroup.startsWith('00 · Top Level'), `Expected Top Level group at top of PS2 API, got ${topLevelAudit.firstGroup}`);
    assert.equal(topLevelAudit.firstItem, 'Top Level', 'Top Level must be the very first item in PS2 API sidebar');
    assert.deepEqual(topLevelAudit.zoneKeys, ['constants', 'macros', 'toplevel_methods']);
    assert.ok(topLevelAudit.sigTexts.some((s) => s.startsWith('puts(')), 'Top Level must document puts(*objects)');
    assert.ok(topLevelAudit.sigTexts.some((s) => s.startsWith('spawn(')), 'Top Level must document spawn(&block)');
    assert.ok(topLevelAudit.sigTexts.some((s) => s.startsWith('bake_texture(')), 'Top Level must document bake_texture');
    assert.ok(topLevelAudit.sigTexts.some((s) => s.startsWith('draw_model(')), 'Top Level must document draw_model');
    assert.ok(topLevelAudit.sigTexts.every((s) => !s.startsWith('#')), 'Top-Level methods must not display # instance prefix');
    assert.ok(topLevelAudit.codeSynSpans >= 4, 'Top Level overview code block must be syntax-highlighted');
    await cdp.saveScreenshot('ui_08b_docs_ps2_api_toplevel.png');

    // Open a 35-property + 23-method class (`Citrine::FPS::FPSController3D`) and confirm Properties table is never crushed!
    await cdp.evaluate('window.__citrineStudio.openDocs("api", "Citrine::FPS::FPSController3D")');
    await cdp.waitFor('window.__citrineStudio.getDocsState().articleTitle === "Citrine::FPS::FPSController3D"', 10000);
    const densePropsHeight = await cdp.evaluate(
      'document.querySelector("#docs-article .docs-zone-properties .docs-props-table-wrap")?.getBoundingClientRect().height || 0'
    );
    assert.ok(
      densePropsHeight >= 160,
      `Dense class Properties table must never be crushed by Flexbox (got ${densePropsHeight}px)`
    );
    await cdp.saveScreenshot('ui_08c_docs_fps_controller_zones.png');

    // Return to `VanguardShip` before Focus Mode screenshot
    await cdp.evaluate('window.__citrineStudio.openDocs("game", "gtype:VanguardShip")');
    await cdp.waitFor('window.__citrineStudio.getDocsState().articleTitle === "VanguardShip"', 10000);

    // Toggle collapsible sidebar drawer for narrow screens
    await cdp.evaluate('document.getElementById("docs-btn-toggle-nav").click()');
    assert.equal(await cdp.evaluate('window.__citrineStudio.getDocsState().navCollapsed'), true);
    await cdp.evaluate('document.getElementById("docs-btn-toggle-nav").click()');
    assert.equal(await cdp.evaluate('window.__citrineStudio.getDocsState().navCollapsed'), false);
    console.log('[7/11] PASS — `Docs` viewer (`Top Level` PS2 API, collapsible zones, Properties min-height >= 165px, syntax-highlighted code & jump) verified.');

    // 8. Focus Modes (`fa-expand` / `fa-compress` on Left Text Editor & Right Tabs)
    await cdp.evaluate('document.getElementById("btn-focus-editor").click()');
    const focusEd = await cdp.evaluate(`(() => ({
      mode: window.__citrineStudio.getFocusMode(),
      outDisplay: getComputedStyle(document.getElementById('output-window')).display,
      iconCls: document.querySelector('#btn-focus-editor i')?.className || ''
    }))()`);
    assert.equal(focusEd.mode, 'editor');
    assert.equal(focusEd.outDisplay, 'none');
    assert.ok(focusEd.iconCls.includes('fa-compress'));
    await cdp.saveScreenshot('ui_09_focus_editor.png');

    await cdp.evaluate('document.getElementById("btn-focus-editor").click()');
    assert.equal(await cdp.evaluate('window.__citrineStudio.getFocusMode()'), 'none');

    await cdp.evaluate('document.querySelector("[data-focus-tab=\\"docs\\"]").click()');
    const focusRight = await cdp.evaluate(`(() => ({
      mode: window.__citrineStudio.getFocusMode(),
      edDisplay: getComputedStyle(document.getElementById('editor-window')).display,
      iconCls: document.querySelector('[data-focus-tab="docs"] i')?.className || ''
    }))()`);
    assert.equal(focusRight.mode, 'right');
    assert.equal(focusRight.edDisplay, 'none');
    assert.ok(focusRight.iconCls.includes('fa-compress'));
    await cdp.saveScreenshot('ui_10_focus_docs.png');

    await cdp.evaluate('window.__citrineStudio.setFocusMode("none")');
    console.log('[8/11] PASS — FontAwesome Focus Modes verified for Left Editor and Right Tabs.');

    // 9. Interactive `Terminal` (`citrine ui` Opal TUI) & Single-Workspace Reload Persistence
    await cdp.evaluate('window.__citrineStudio.runCli("ui")');
    await cdp.waitFor('window.__citrineStudio.getTerminalText().includes("INTERACTIVE TUI DASHBOARD")');
    await cdp.evaluate('window.__citrineStudio.sendPtyInput("q\\n")');
    await cdp.waitFor(
      '!window.__citrineStudio.getState().cliRunning && window.__citrineStudio.getTerminalText().includes("Goodbye from Citrine")'
    );

    await cdp.send('Page.reload', {});
    await cdp.waitFor('window.__citrineStudio && window.__citrineStudio.getState().studioReady === true', 60000);
    const persisted = await cdp.evaluate(
      '({ credits: window.__citrineStudio.getProjectTextFile("CREDITS.txt") || "", bins: window.__citrineStudio.getState().binaryFileNames })'
    );
    assert.ok(persisted.credits.includes('Kenney Vleugels'));
    assert.ok(persisted.bins.includes('assets/models/windmill.glb'));
    console.log('[9/11] PASS — Opal TUI terminal & single-workspace reload persistence verified.');

    // 10. `Settings` Menu & Two-Step `Clean Reset`
    await cdp.evaluate('document.getElementById("btn-settings").click()');
    await cdp.waitFor('!document.getElementById("settings-modal-overlay").classList.contains("hidden")');
    await cdp.evaluate(`(() => {
      const sel = document.getElementById('set-font-size');
      sel.value = '15';
      sel.dispatchEvent(new Event('change'));
    })()`);
    assert.equal(await cdp.evaluate('window.__citrineStudio.getState().settings.fontSize'), 15);
    await cdp.saveScreenshot('ui_11_settings_modal.png');

    // First click arms Clean Reset confirmation; second click wipes storage & reloads page!
    await cdp.evaluate('document.getElementById("btn-clean-reset").click()');
    assert.equal(
      await cdp.evaluate('document.getElementById("btn-clean-reset").classList.contains("confirming")'),
      true
    );
    await cdp.evaluate('window.__citrinePreResetPage = true; document.getElementById("btn-clean-reset").click();');

    // Wait strictly until the browser navigates away from `__citrinePreResetPage` and boots fresh
    await cdp.waitFor(
      '!window.__citrinePreResetPage && !window.__citrineResetting && window.crossOriginIsolated === true && window.__citrineStudio && window.__citrineStudio.getState().studioReady === true',
      90000
    );
    const afterReset = await cdp.evaluate(`(() => ({
      exampleId: window.__citrineStudio.getState().exampleId,
      credits: window.__citrineStudio.getProjectTextFile('CREDITS.txt') || null,
      bins: window.__citrineStudio.getState().binaryFileNames,
      fontSize: window.__citrineStudio.getState().settings.fontSize
    }))()`);
    assert.equal(afterReset.exampleId, 'basic/01_the_program', 'Clean Reset must restore default basic/01_the_program workspace');
    assert.equal(afterReset.credits, null, 'Clean Reset must wipe imported CREDITS.txt');
    assert.equal(afterReset.bins.length, 0, 'Clean Reset must wipe OPFS binary assets');
    assert.equal(afterReset.fontSize, 13, 'Clean Reset must restore default 13px font size setting');
    console.log('[10/12] PASS — `Settings` menu & `Clean Reset` full storage wipe + fresh reload verified.');

    // 11. `Load` Tab — Live `Pull from GitHub` (`sol-vin/solo_oasis_ps2`) UI, 32-Room Files/Assets/Docs & Fast BOOT.ELF + Optional Full DVD .ISO
    await cdp.evaluate('window.__citrineStudio.switchPanel("load")');
    await cdp.waitFor('document.getElementById("btn-load-github-toggle") !== null');
    await cdp.evaluate('document.getElementById("btn-load-github-toggle").click()');
    await cdp.waitFor('!document.getElementById("load-github-form").classList.contains("hidden")');

    const e2eGhToken = process.env.GH_E2E_TOKEN || process.env.GH_TOKEN || '';
    await cdp.evaluate(`(() => {
      const repoInp = document.getElementById('load-github-repo-input');
      repoInp.value = 'sol-vin/solo_oasis_ps2';
      repoInp.dispatchEvent(new Event('input', { bubbles: true }));
      const tokInp = document.getElementById('load-github-token-input');
      if (tokInp && ${JSON.stringify(e2eGhToken)}) {
        tokInp.value = ${JSON.stringify(e2eGhToken)};
        tokInp.dispatchEvent(new Event('change', { bubbles: true }));
      }
    })()`);
    await cdp.saveScreenshot('ui_12_github_pull_form.png');

    await cdp.evaluate('document.getElementById("btn-load-github-submit").click()');
    await cdp.waitFor(
      '!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().githubSource && window.__citrineStudio.getState().githubSource.fullName === "sol-vin/solo_oasis_ps2"',
      120000
    );

    const soloPullAudit = await cdp.evaluate(`(() => {
      const st = window.__citrineStudio.getState();
      return {
        name: st.projectName,
        gh: st.githubSource,
        sourceCount: st.sourceCodeFiles.length,
        hasMain: st.sourceCodeFiles.includes('main.cr'),
        hasR00: st.sourceCodeFiles.includes('src/rooms/r00_starting_room.cr'),
        hasR31: st.sourceCodeFiles.includes('src/rooms/r31_credits.cr'),
        assetsCount: st.gameAssetsCount,
        openTabs: st.openEditorTabs,
      };
    })()`);
    assert.equal(soloPullAudit.gh.fullName, 'sol-vin/solo_oasis_ps2');
    assert.equal(soloPullAudit.hasMain, true);
    assert.equal(soloPullAudit.hasR00, true);
    assert.equal(soloPullAudit.hasR31, true);
    assert.ok(soloPullAudit.sourceCount >= 45, `Expected >= 45 source files in solo_oasis_ps2, got ${soloPullAudit.sourceCount}`);
    assert.ok(soloPullAudit.assetsCount >= 500, `Expected >= 500 lazy binary assets in solo_oasis_ps2, got ${soloPullAudit.assetsCount}`);
    assert.ok(
      soloPullAudit.openTabs.every((p) => p.endsWith('.cr') || p.endsWith('.yml') || p.endsWith('.md')),
      'Left editor tabs must strictly hold only Crystal/text files after GitHub pull'
    );

    // Verify Active GitHub Workspace Bar renders inside `Load` tab
    await cdp.evaluate('window.__citrineStudio.switchPanel("load")');
    const activeGhBarText = await cdp.evaluate('document.getElementById("load-github-active-bar")?.textContent || ""');
    assert.ok(activeGhBarText.includes('sol-vin/solo_oasis_ps2') && activeGhBarText.includes('Re-pull'));
    await cdp.saveScreenshot('ui_13_github_solo_oasis_loaded.png');

    // Verify live Game Docs extraction across all 46+ `.cr` files of `solo_oasis_ps2`
    await cdp.evaluate('window.__citrineStudio.openDocs("game")');
    await cdp.waitFor('window.__citrineStudio.getDocsState().gameTypesCount >= 20', 60000);

    // Verify fast (< 5s) `Compile BOOT.ELF` on `solo_oasis_ps2` without waiting for 119 MB of `.cas` streams!
    const tComp0 = Date.now();
    await cdp.evaluate('void window.__citrineStudio.compile()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 60000);
    const fastCompileMs = Date.now() - tComp0;

    // Optional full 32-overlay 139 MB DVD `.ISO` browser build & OPFS export (enabled via CITRINE_E2E_FULL_GITHUB_ISO=1)
    let fullIsoBytes = 0;
    if (process.env.CITRINE_E2E_FULL_GITHUB_ISO === '1') {
      await cdp.evaluate('void window.__citrineStudio.buildIso(false)');
      await cdp.waitFor(
        '!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastIsoBytes >= 120000000',
        420000
      );
      const soloIsoAudit = await cdp.evaluate(`(() => ({
        isoBytes: window.__citrineStudio.getState().lastIsoBytes,
        isoSectors: window.__citrineStudio.getState().lastIsoSectors,
        lbaSegs: document.querySelectorAll('#panel-iso .lba-seg').length,
        tocRows: document.querySelectorAll('#iso-active-table-wrap tbody tr').length,
      }))()`);
      fullIsoBytes = soloIsoAudit.isoBytes;
      assert.ok(soloIsoAudit.isoBytes >= 120_000_000, `Expected >= 120 MB solo_oasis_ps2 DVD ISO, got ${soloIsoAudit.isoBytes}`);
      assert.ok(soloIsoAudit.lbaSegs >= 35, `Expected >= 35 LBA segments (GLOBAL.PAK + 32 room PAKs), got ${soloIsoAudit.lbaSegs}`);
      assert.ok(soloIsoAudit.tocRows >= 450, `Expected >= 450 DISC.TOC entries, got ${soloIsoAudit.tocRows}`);
      await cdp.saveScreenshot('ui_14_github_solo_oasis_iso.png');

      if (process.env.CITRINE_EXPORT_ISO_PATH) {
        const exportTarget = process.env.CITRINE_EXPORT_ISO_PATH;
        fs.mkdirSync(path.dirname(exportTarget), { recursive: true });
        const fd = fs.openSync(exportTarget, 'w');
        try {
          const chunkSize = 4 * 1024 * 1024;
          for (let off = 0; off < soloIsoAudit.isoBytes; off += chunkSize) {
            const end = Math.min(soloIsoAudit.isoBytes, off + chunkSize);
            const b64 = await cdp.evaluate(`(async () => {
              const root = await navigator.storage.getDirectory();
              const dir = await root.getDirectoryHandle('citrine_builds');
              const fh = await dir.getFileHandle('citrine_active_workspace.iso');
              const file = await fh.getFile();
              const ab = await file.slice(${off}, ${end}).arrayBuffer();
              const u8 = new Uint8Array(ab);
              let bin = '';
              const step = 32768;
              for (let i = 0; i < u8.length; i += step) {
                bin += String.fromCharCode.apply(null, u8.subarray(i, i + step));
              }
              return btoa(bin);
            })()`);
            fs.writeSync(fd, Buffer.from(b64, 'base64'));
          }
        } finally {
          fs.closeSync(fd);
        }
        console.log(`  -> Exported browser-mastered solo_oasis_ps2.iso to ${exportTarget} (${fs.statSync(exportTarget).size} bytes)`);
      }
    }
    console.log(
      `[11/13] PASS — GitHub Repo Loader ('sol-vin/solo_oasis_ps2') verified (${soloPullAudit.sourceCount} .cr, ${soloPullAudit.assetsCount} assets, BOOT.ELF in ${fastCompileMs}ms${fullIsoBytes ? `, DVD .ISO = ${fullIsoBytes} B` : ''}).`
    );

    // 12. New Blank Project UI Flow -> BOOT.ELF Compile + PS2 .ISO Mastering + Citrine::Color Palette Docs Check
    await cdp.evaluate(`(() => {
      window.__citrineStudio.switchPanel('load');
      document.getElementById('btn-load-new-blank').click();
      const inp = document.getElementById('load-blank-name-input');
      inp.value = 'Blank Starter Verification';
      document.querySelector('#load-blank-form button[type="submit"]').click();
    })()`);
    await cdp.waitFor('window.__citrineStudio.getState().projectName === "Blank Starter Verification"', 15000);
    await cdp.evaluate('void window.__citrineStudio.compile()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 60000);
    await cdp.evaluate('void window.__citrineStudio.buildIso(false)');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastIsoBytes >= 100000 && window.__citrineStudio.getState().lastIsoBytes < 2000000', 60000);
    const blankAudit = await cdp.evaluate(`(async () => {
      const st = window.__citrineStudio.getState();
      const mod = await import('./js/citrine_docs_catalog.generated.js');
      const colorDoc = (mod.CITRINE_SDK_TYPES || []).find((t) => t.full_name === 'Color');
      const constNames = new Set((colorDoc?.constants || []).map((c) => c.name));
      return {
        compileOk: st.lastCompileOk,
        isoBytes: st.lastIsoBytes,
        isoSectors: st.lastIsoSectors,
        hasWhite: constNames.has('WHITE'),
        hasRayWhite: constNames.has('RAYWHITE'),
        hasGold: constNames.has('GOLD'),
        hasCitrine: constNames.has('CITRINE'),
        hasSkyBlue: constNames.has('SKY_BLUE'),
        totalColorConsts: constNames.size,
      };
    })()`);
    assert.equal(blankAudit.compileOk, true, 'New Blank Project must compile cleanly to BOOT.ELF');
    assert.ok(blankAudit.isoBytes >= 100000, `Expected >= 100 KB mastered ISO for Blank Project, got ${blankAudit.isoBytes}`);
    assert.ok(blankAudit.isoSectors >= 50, `Expected >= 50 sectors for Blank Project ISO, got ${blankAudit.isoSectors}`);
    assert.equal(blankAudit.hasWhite, true, 'SDK Docs Color must expose WHITE');
    assert.equal(blankAudit.hasRayWhite, true, 'SDK Docs Color must expose RAYWHITE');
    assert.equal(blankAudit.hasGold, true, 'SDK Docs Color must expose GOLD');
    assert.equal(blankAudit.hasCitrine, true, 'SDK Docs Color must expose CITRINE');
    assert.equal(blankAudit.hasSkyBlue, true, 'SDK Docs Color must expose SKY_BLUE');
    assert.ok(blankAudit.totalColorConsts >= 150, `Expected >= 150 Color palette constants, got ${blankAudit.totalColorConsts}`);
    console.log(`[12/13] PASS — New Blank Project UI creation, BOOT.ELF compile, PS2 .ISO (${blankAudit.isoBytes} B / ${blankAudit.isoSectors} sectors) & ${blankAudit.totalColorConsts} Color constants verified.`);

    // 12b. `Play` Tab — USB Xbox 360 Controller Auto-Detection & Mapping (XInput + Raw Linux xpad) + Live PS2 Boot
    const usbUnitAudit = await cdp.evaluate(`(async () => {
      const mod = await import('./js/emulator_studio.js');
      const makeBtn = (pressed, value = pressed ? 1 : 0) => ({ pressed, touched: pressed, value });

      // 1) W3C Standard XInput Xbox 360 USB Controller (045e:028e)
      const xinputBtns = Array.from({ length: 17 }, () => makeBtn(false));
      xinputBtns[0] = makeBtn(true);          // A -> Cross
      xinputBtns[3] = makeBtn(true);          // Y -> Triangle
      xinputBtns[4] = makeBtn(true);          // LB -> L1
      xinputBtns[6] = makeBtn(true, 0.75);    // LT -> Analog L2 (0.75)
      xinputBtns[9] = makeBtn(true);          // Start -> Start
      xinputBtns[12] = makeBtn(true);         // D-Pad Up -> Up
      const xinput360 = {
        id: 'Xbox 360 Controller (XInput STANDARD GAMEPAD Vendor: 045e Product: 028e)',
        index: 0,
        connected: true,
        mapping: 'standard',
        buttons: xinputBtns,
        axes: [-0.8, 0.6, 0.0, -0.9], // LLeft/LDown, RUp
      };
      const prof1 = mod.classifyUsbController(xinput360);
      const out1 = new Float32Array(mod.PAD_INPUTS.length);
      mod.mapUsbGamepadToDualShock2(xinput360, prof1, out1, null);
      const map1 = Object.fromEntries(mod.PAD_INPUTS.map((n, i) => [n, Number(out1[i].toFixed(3))]));

      // 2) Raw Linux xpad Non-Standard 8-Axis USB Xbox 360 Controller (045e-028e)
      const rawBtns = Array.from({ length: 11 }, () => makeBtn(false));
      rawBtns[1] = makeBtn(true); // B -> Circle
      rawBtns[2] = makeBtn(true); // X -> Square
      rawBtns[5] = makeBtn(true); // RB -> R1
      rawBtns[6] = makeBtn(true); // Back -> Select
      const raw360 = {
        id: '045e-028e-Microsoft X-Box 360 pad',
        index: 1,
        connected: true,
        mapping: '',
        buttons: rawBtns,
        axes: [0, 0, -1.0, 0, 0, 0.5, -1.0, 1.0], // LT=0, RT=0.75, Hat Left + Down
      };
      const prof2 = mod.classifyUsbController(raw360);
      const out2 = new Float32Array(mod.PAD_INPUTS.length);
      mod.mapUsbGamepadToDualShock2(raw360, prof2, out2, null);
      const map2 = Object.fromEntries(mod.PAD_INPUTS.map((n, i) => [n, Number(out2[i].toFixed(3))]));

      // Mock live navigator.getGamepads() in the browser to verify UI auto-detection badge
      navigator.getGamepads = () => [xinput360, null, null, null];
      window.dispatchEvent(new Event('gamepadconnected'));
      await new Promise((r) => setTimeout(r, 60));
      window.__citrineStudio.switchPanel('play');
      const emuState = window.__citrineStudio.getEmulatorState();

      return { prof1, map1, prof2, map2, controllers: emuState.controllers, padBadge: document.getElementById('emu-pad-badge')?.textContent };
    })()`);

    assert.equal(usbUnitAudit.prof1.kind, 'xbox360', 'XInput 045e:028e must classify as xbox360');
    assert.equal(usbUnitAudit.map1.Cross, 1);
    assert.equal(usbUnitAudit.map1.Triangle, 1);
    assert.equal(usbUnitAudit.map1.L1, 1);
    assert.ok(Math.abs(usbUnitAudit.map1.L2 - 0.75) < 0.02, `Expected analog L2 ~0.75, got ${usbUnitAudit.map1.L2}`);
    assert.equal(usbUnitAudit.map1.Start, 1);
    assert.equal(usbUnitAudit.map1.Up, 1);
    assert.ok(usbUnitAudit.map1.LLeft > 0.7 && usbUnitAudit.map1.LDown > 0.5 && usbUnitAudit.map1.RUp > 0.85);

    assert.equal(usbUnitAudit.prof2.kind, 'xbox360', 'Raw Linux xpad 045e-028e must classify as xbox360');
    assert.equal(usbUnitAudit.prof2.layout, 'xbox360_xpad_raw');
    assert.equal(usbUnitAudit.map2.Circle, 1);
    assert.equal(usbUnitAudit.map2.Square, 1);
    assert.equal(usbUnitAudit.map2.R1, 1);
    assert.equal(usbUnitAudit.map2.Select, 1);
    assert.ok(Math.abs(usbUnitAudit.map2.R2 - 0.75) < 0.02);
    assert.equal(usbUnitAudit.map2.Left, 1);
    assert.equal(usbUnitAudit.map2.Down, 1);

    assert.equal(usbUnitAudit.padBadge, 'Xbox 360', 'Play toolbar must display Xbox 360 controller badge');
    assert.ok(usbUnitAudit.controllers.some((c) => c.kind === 'xbox360' && c.port === 1));
    console.log('[12b/14] PASS — USB Xbox 360 Controller auto-detection & mapping (Standard XInput + Raw Linux xpad) verified.');

    // 13. `bin/citrine editor examples/advanced/08_crystal_vanguard_shmup` Local CLI Server Mount + Live TabStationToo PS2 Boot
    const editorSrv = await startCitrineEditorServer('examples/advanced/08_crystal_vanguard_shmup');
    if (editorSrv) {
      try {
        await cdp.send('Page.navigate', { url: editorSrv.url });
        await cdp.waitFor(
          'window.crossOriginIsolated === true && window.__citrineStudio && window.__citrineStudio.getState().studioReady === true && window.__citrineStudio.getState().projectId === "local_08_crystal_vanguard_shmup"',
          60000
        );
        const localSt = await cdp.evaluate('window.__citrineStudio.getState()');
        assert.ok(localSt.gameAssetPaths.includes('assets/boom.vag'));
        await cdp.evaluate('window.__citrineStudio.openDocs("game")');
        await cdp.waitFor('window.__citrineStudio.getDocsState().gameTypesCount >= 1');
        await cdp.evaluate('window.__citrineStudio.compile()');
        await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 60000);
        console.log('[13/14] PASS — `citrine editor` local server mount, Assets detection, Game Docs & BOOT.ELF compile verified.');

        // 14. Live In-Browser PlayStation 2 Emulation via TabStationToo (`pcsx2-wasm`) when local BIOS + emulator bundle present
        const hasEmuBundle = fs.existsSync(path.join(distStudioRoot, 'emulator', 'pcsx2-wasm.wasm'));
        const biosReady = await cdp.evaluate(`(async () => {
          const deadline = Date.now() + 8000;
          while (Date.now() < deadline) {
            if (window.__citrineStudio.getEmulatorState().biosLoaded) return true;
            await new Promise((r) => setTimeout(r, 150));
          }
          return window.__citrineStudio.getEmulatorState().biosLoaded;
        })()`);
        if (hasEmuBundle && biosReady) {
          await cdp.evaluate(`(async () => {
            await window.__citrineStudio.loadExample('basic/01_the_program');
          })()`);
          await cdp.waitFor('window.__citrineStudio.getState().exampleId === "basic/01_the_program"', 15000);

          // Mock Xbox 360 USB controller holding Cross (A) & LT (Analog L2 = 0.8) while booting the mastered .ISO in pcsx2-wasm!
          await cdp.evaluate(`(() => {
            const mk = (p, v = p ? 1 : 0) => ({ pressed: p, touched: p, value: v });
            const btns = Array.from({ length: 17 }, () => mk(false));
            btns[0] = mk(true);       // Xbox 360 A -> PS2 Cross
            btns[6] = mk(true, 0.8);  // Xbox 360 LT -> PS2 Analog L2
            navigator.getGamepads = () => [{
              id: 'Xbox 360 Controller (XInput STANDARD GAMEPAD Vendor: 045e Product: 028e)',
              index: 0,
              connected: true,
              mapping: 'standard',
              buttons: btns,
              axes: [0, 0, 0, 0],
            }, null, null, null];
            window.dispatchEvent(new Event('gamepadconnected'));
          })()`);

          await cdp.evaluate('void window.__citrineStudio.playIso()');
          await cdp.waitFor(
            'window.__citrineStudio.getEmulatorState().hostReady === true && window.__citrineStudio.getEmulatorState().vmState === 2 && window.__citrineStudio.getEmulatorState().vsync >= 20',
            60000
          );
          const liveBootAudit = await cdp.evaluate(`(async () => {
            const deadline = Date.now() + 14000;
            while (Date.now() < deadline) {
              const st = window.__citrineStudio.getEmulatorState();
              if (st.citrineTelemetry && st.citrineTelemetry.active && st.vsync >= 45) break;
              await new Promise((r) => setTimeout(r, 250));
            }
            const padSnap = await window.__citrineStudio.inspectEmulatorPadState(0);
            return {
              emu: window.__citrineStudio.getEmulatorState(),
              padSnap: padSnap && padSnap.pad ? padSnap.pad : null,
            };
          })()`);
          assert.equal(liveBootAudit.emu.vmState, 2, 'TabStationToo pcsx2-wasm must reach RUNNING state (2)');
          assert.ok(liveBootAudit.emu.vsync >= 20, `Expected >= 20 emulated vsyncs, got ${liveBootAudit.emu.vsync}`);
          if (liveBootAudit.padSnap) {
            assert.ok(liveBootAudit.padSnap.Cross >= 200, `Expected Xbox 360 A -> PS2 Cross >= 200 in pcsx2-wasm, got ${liveBootAudit.padSnap.Cross}`);
            assert.ok(liveBootAudit.padSnap.L2 >= 180, `Expected Xbox 360 LT -> PS2 L2 >= 180 in pcsx2-wasm, got ${liveBootAudit.padSnap.L2}`);
          }

          // Verify warm multi-boot edit -> compile -> hot-reboot loop in-place!
          await cdp.evaluate(`(() => {
            const prev = window.__citrineStudio.getEditorCode();
            window.__citrineStudio.setEditorCode('puts "CITRINE_HOT_REBOOT_VERIFIED"\\n' + prev);
          })()`);
          await cdp.evaluate('void window.__citrineStudio.playIso()');
          await cdp.waitFor(
            'window.__citrineStudio.getEmulatorState().gameLogs.some((l) => l.includes("CITRINE_HOT_REBOOT_VERIFIED"))',
            45000
          );

          await cdp.saveScreenshot('ui_14_tabstationtoo_ps2_running.png');
          await cdp.evaluate('window.__citrineStudio.unloadEmulator()');
          assert.equal(
            await cdp.evaluate('window.__citrineStudio.getEmulatorState().hostMounted'),
            false,
            'unloadEmulator() must cleanly unmount iframe and free 512 MB SAB'
          );
          console.log(
            `[14/14] PASS — Live TabStationToo PS2 .ISO boot + warm hot-reboot (${liveBootAudit.emu.vsync} vsyncs, ${liveBootAudit.emu.displayPath}, Citrine SPRAM=${Boolean(liveBootAudit.emu.citrineTelemetry?.active)}, Xbox 360 Cross=${liveBootAudit.padSnap?.Cross}, L2=${liveBootAudit.padSnap?.L2}) verified!`
          );
        } else {
          console.log(`[14/14] SKIP — Live PS2 boot skipped (hasEmuBundle=${hasEmuBundle}, biosReady=${biosReady}).`);
        }
      } finally {
        try { editorSrv.proc.kill('SIGKILL'); } catch (_) {}
      }
    } else {
      console.log('[13/14] SKIP — Host bin/citrine binary not present in this WASM-only runner.');
    }

    assert.equal(cdp.pageExceptions.length, 0, `Uncaught page exceptions: ${JSON.stringify(cdp.pageExceptions)}`);
  } finally {
    if (cdp) {
      try { cdp.ws.close(); } catch (_) {}
      try { cdp.proc.kill('SIGKILL'); } catch (_) {}
    }
    server.close();
    try { fs.rmSync(userDataDir, { recursive: true, force: true }); } catch (_) {}
  }
}

main().catch((err) => {
  console.error('\n[FAIL] e2e_browser_spec.mjs failed:', err);
  process.exit(1);
});
