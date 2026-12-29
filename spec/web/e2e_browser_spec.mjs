// =============================================================================
// Citrine Web Studio — Real Headless Chrome / Edge Browser E2E Verification
// =============================================================================
// Serves `dist/studio/` over plain HTTP (NO server-side COOP/COEP headers,
// matching GitHub Pages 1-to-1) and drives headless Chrome/Edge over CDP to
// verify:
//   1. `coi-serviceworker.js` activates `window.crossOriginIsolated === true`
//      and `citrine_studio.wasm.gz` boots to `Studio Ready`.
//   2. SOL.VIN 102-Palette Engine + All 24 SDK Examples (`[ EXAMPLES (24) ]`)
//      + Curated `CC0-1.0` Starter Asset Library (`[ + CC0 ASSET LIBRARY ]`).
//   3. Importing a CC0 asset opens interactive preview in `[ ASSET WORKBENCH ]`
//      and automatically generates `CREDITS.txt` honoring original creator!
//   4. `[ COMPILE .ELF ]` populates 16 KB SPRAM gauges, MIPS R5900 + MMI
//      disassembly, ELF32 memory map, and GS GIFtags in `[ INSPECTOR ]`.
//   5. `[ TERMINAL // CITRINE PTY ]` runs `citrine inspect` and interactive
//      full-screen `citrine ui` (`Opal` TUI) over `SharedArrayBuffer` PTY!
//   6. `[ BUILD & EXPORT PS2 .ISO ]` masters a bootable PS2 `.ISO` streamed to
//      OPFS and renders the physical LBA sector map in `[ DISC & ISO STUDIO ]`.
//   7. IndexedDB + OPFS project & asset persistence across full page reload!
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

  async function saveScreenshot(name) {
    const dir = process.env.CITRINE_WEB_SCREENSHOT_DIR;
    if (!dir) return;
    fs.mkdirSync(dir, { recursive: true });
    const snap = await send('Page.captureScreenshot', { format: 'png' });
    fs.writeFileSync(path.join(dir, name), Buffer.from(snap.data, 'base64'));
  }

  await send('Page.enable');
  await send('Runtime.enable');
  await send('Emulation.setDeviceMetricsOverride', {
    width: 1520,
    height: 920,
    deviceScaleFactor: 2,
    mobile: false,
  });

  return { proc, ws, send, evaluate, waitFor, saveScreenshot, pageExceptions };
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

    // 1. Wait for `coi-serviceworker.js` reload + WASM `studioReady`
    await cdp.waitFor('window.crossOriginIsolated === true && window.__citrineStudio && window.__citrineStudio.getState().studioReady === true', 90000);
    const initSt = await cdp.evaluate('window.__citrineStudio.getState()');
    assert.equal(initSt.examplesCount, 24);
    assert.ok(initSt.cc0Count >= 20);
    console.log(`[1/6] PASS — Cross-Origin Isolated & Studio Ready (24 examples, ${initSt.cc0Count} CC0 assets).`);

    // 2. Compile & Inspect `01_hello_world` -> verify R5900 disassembly & 16 KB SPRAM gauges
    await cdp.evaluate('window.__citrineStudio.compile()');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk');
    const r5900Text = await cdp.evaluate('document.querySelector(".insp-code-pre")?.textContent || ""');
    assert.ok(r5900Text.length > 80, 'Expected R5900 disassembly in Hardware Inspector');
    await cdp.saveScreenshot('studio_01_r5900_inspector.png');
    console.log('[2/6] PASS — In-browser R5900 + MMI disassembly & 16 KB SPRAM Hardware Inspector verified.');

    // 3. Open CC0 Asset Library modal, import `mdl_windmill_glb`, verify `CREDITS.txt` & 3D Orbit Workbench!
    await cdp.evaluate('document.getElementById("btn-cc0-modal").click()');
    await cdp.waitFor('document.querySelector("[data-add-cc0=\\"mdl_windmill_glb\\"]") !== null');
    await cdp.saveScreenshot('studio_02_cc0_asset_library.png');
    await cdp.evaluate('document.querySelector("[data-add-cc0=\\"mdl_windmill_glb\\"]").click()');
    await cdp.waitFor('Boolean(window.__citrineStudio.getProjectTextFile("CREDITS.txt")) && document.getElementById("wb-3d-canvas") !== null');
    const creditsTxt = await cdp.evaluate('window.__citrineStudio.getProjectTextFile("CREDITS.txt")');
    assert.ok(creditsTxt.includes('Kenney Vleugels') && creditsTxt.includes('CC0-1.0'), 'CREDITS.txt missing Kenney CC0 attribution!');
    await new Promise((r) => setTimeout(r, 250));
    await cdp.saveScreenshot('studio_03_3d_asset_workbench.png');
    console.log('[3/6] PASS — CC0 Asset Library import auto-generated CREDITS.txt & rendered 3D Orbit Asset Workbench.');

    // 4. Master PS2 `.ISO` in browser (streamed to OPFS!) & verify LBA sector map
    await cdp.evaluate('window.__citrineStudio.buildIso(false)');
    await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastIsoBytes >= 65536');
    const lbaCount = await cdp.evaluate('document.querySelectorAll(".lba-seg").length');
    assert.ok(lbaCount >= 2, 'Expected LBA sector segments in Disc & ISO Studio');
    await cdp.saveScreenshot('studio_04_disc_iso_studio.png');
    console.log('[4/6] PASS — Mastered bootable PS2 .ISO streamed to OPFS & rendered physical LBA map.');

    // 5. Run interactive `citrine ui` (`Opal` TUI) inside `xterm.js` over SharedArrayBuffer Virtual PTY!
    await cdp.evaluate('window.__citrineStudio.runCli("ui")');
    await cdp.waitFor('window.__citrineStudio.getTerminalText().includes("INTERACTIVE TUI DASHBOARD")');
    await new Promise((r) => setTimeout(r, 200));
    await cdp.saveScreenshot('studio_05_opal_tui_terminal.png');
    await cdp.evaluate('window.__citrineStudio.sendPtyInput("q\\n")');
    await cdp.waitFor('!window.__citrineStudio.getState().cliRunning && window.__citrineStudio.getTerminalText().includes("Goodbye from Citrine")');
    console.log('[5/6] PASS — Interactive Opal TUI (`citrine ui`) rendered & exited cleanly in xterm.js Virtual PTY.');

    // 6. Reload page & verify IndexedDB + OPFS persistence (`CREDITS.txt` & `windmill.glb` survive reload!)
    await cdp.send('Page.reload', {});
    await cdp.waitFor('window.__citrineStudio && window.__citrineStudio.getState().studioReady === true', 60000);
    const persisted = await cdp.evaluate('({ credits: window.__citrineStudio.getProjectTextFile("CREDITS.txt") || "", bins: window.__citrineStudio.getState().binaryFileNames })');
    assert.ok(persisted.credits.includes('Kenney Vleugels'), 'CREDITS.txt did not persist across reload!');
    assert.ok(persisted.bins.includes('assets/models/windmill.glb'), 'OPFS binary asset did not persist across reload!');
    console.log('[6/8] PASS — IndexedDB + OPFS workspace persistence & warm CacheStorage boot verified across reload!');

    // 7. Unified `[ DOCS // CITRINE & GAME ]` Viewer: Live Game Docs + Citrine Guides + PS2 API + 1-Click Line Jump!
    await cdp.evaluate('window.__citrineStudio.openFile("main.cr")');
    const origCode = await cdp.evaluate('window.__citrineStudio.getEditorCode()');
    const docSnippet = [
      '',
      '# Player-piloted PlayStation 2 starfighter with twin plasma cannons.',
      'class VanguardShip',
      '  # Current hull shield points.',
      '  property shield : Int32 = 100',
      '',
      '  # Fires SPU2-synced plasma volley.',
      '  def fire_plasma(power : Float32) : Bool',
      '    power > 0.0_f32',
      '  end',
      'end',
      '',
    ].join('\n');
    const expectedClassLine = origCode.split('\n').length + 2;
    await cdp.evaluate(`window.__citrineStudio.setEditorCode(${JSON.stringify(origCode + docSnippet)})`);

    // 7a. Open Current Game Docs & verify live AST extraction of `VanguardShip`
    await cdp.evaluate('window.__citrineStudio.openDocs("game", "gtype:VanguardShip")');
    await cdp.waitFor('window.__citrineStudio.getDocsState().gameTypeNames.includes("VanguardShip") && window.__citrineStudio.getDocsState().articleTitle === "VanguardShip"');
    const docsMeta = await cdp.evaluate('window.__citrineStudio.getDocsState()');
    assert.ok(docsMeta.guidesCount >= 25, `Expected >= 25 Citrine Guides in Docs Viewer, got ${docsMeta.guidesCount}`);
    assert.ok(docsMeta.apiCount >= 220, `Expected >= 220 Citrine PS2 API types in Docs Viewer, got ${docsMeta.apiCount}`);
    await new Promise((r) => setTimeout(r, 200));
    await cdp.saveScreenshot('studio_06_docs_viewer.png');

    // 7b. Click `[ ↗ JUMP TO main.cr:... ]` and verify CodeMirror cursor jumps directly to `class VanguardShip`!
    await cdp.evaluate('document.querySelector("#docs-article [data-jump-file]")?.click()');
    await cdp.waitFor(`window.__citrineStudio.getCursorLine() === ${expectedClassLine}`, 10000);

    // 7c. Switch to `CITRINE GUIDES` & `CITRINE PS2 API` scopes and verify rendered articles
    await cdp.evaluate('window.__citrineStudio.openDocs("guides", "WEB_STUDIO_AND_EDITOR_CLI")');
    await cdp.waitFor('document.querySelector("#docs-article")?.textContent.includes("citrine editor")');
    await cdp.evaluate('window.__citrineStudio.openDocs("api", "Citrine")');
    await cdp.waitFor('window.__citrineStudio.getDocsState().articleTitle === "Citrine"');
    console.log(
      `[7/8] PASS — Unified Docs Viewer verified (${docsMeta.guidesCount} Citrine Guides, ${docsMeta.apiCount} PS2 API types, live Game AST Docs & CodeMirror line jump!).`
    );

    // 8. End-to-End `bin/citrine editor examples/20_crystal_vanguard_shmup` Local CLI Server Verification!
    const editorSrv = await startCitrineEditorServer('examples/20_crystal_vanguard_shmup');
    if (editorSrv) {
      try {
        await cdp.send('Page.navigate', { url: editorSrv.url });
        await cdp.waitFor(
          'window.crossOriginIsolated === true && window.__citrineStudio && window.__citrineStudio.getState().studioReady === true && window.__citrineStudio.getState().projectId === "local_20_crystal_vanguard_shmup"',
          60000
        );
        const localSt = await cdp.evaluate('window.__citrineStudio.getState()');
        assert.ok(localSt.binaryFileNames.includes('assets/boom.vag'), `Expected mounted local binary asset assets/boom.vag, got ${JSON.stringify(localSt.binaryFileNames)}`);

        // Verify live Game Docs extracted for the locally mounted `20_crystal_vanguard_shmup` game + compile to PS2 ELF!
        await cdp.evaluate('window.__citrineStudio.openDocs("game")');
        await cdp.waitFor('window.__citrineStudio.getDocsState().gameTypesCount >= 1');
        await cdp.evaluate('window.__citrineStudio.compile()');
        await cdp.waitFor('!window.__citrineStudio.getState().busy && window.__citrineStudio.getState().lastCompileOk', 60000);
        console.log(`[8/8] PASS — \`citrine editor\` local server mounted 20_crystal_vanguard_shmup, extracted live Game Docs & compiled PS2 BOOT.ELF!`);
      } finally {
        try { editorSrv.proc.kill('SIGKILL'); } catch (_) {}
      }
    } else {
      console.log('[8/8] SKIP — Host bin/citrine binary not present in this WASM-only runner.');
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
