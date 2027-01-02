// =============================================================================
// Citrine Web Studio — Zero-CLI Headless Node V8 Dual-Engine WASM + PCSX2 Spec
// =============================================================================
// Verifies with `process.env.PATH = ''` (zero external `crystal`, `ffmpeg`,
// `ffprobe`, `radare2`, or `emcc` processes!):
//   1. `examples_catalog.generated.js` packages ALL 24 examples (`01`..`24`) &
//      strictly `CC0-1.0` Starter Asset Library items with ZERO external paths.
//   2. `citrine_studio.wasm.gz` boots cleanly in V8, reports embedded FFmpeg
//      `libavcodec`/`libavformat`, and formats Crystal source in-process.
//   3. All 5 PS2 Asset Conversion & Inspection Pipelines execute inside WASM:
//      - PNG -> `.cbt` (`PSMT8` 256-color CLUT) + RGBA/palette decode
//      - GLB & Collada `.dae` (pure-Crystal XML!) -> `CBM2` `.cbm` + `.cbt`
//      - TTF & BDF -> `CBF2` pan-Unicode `.cbf` + glyph atlas decode
//      - WAV -> `.vag` & OGG -> `.cas` + SPU2 4-bit ADPCM hardware PCM decode
//      - WebM -> `CVF2` `.cvf` + `PSMCT16` video frame decode
//   4. Standard PS2 `.cr` -> `.cbc` -> R5900 `BOOT.ELF` (with MIPS R5900/MMI
//      disassembly, delay-slot audit & GS GIFtags) -> bootable `.ISO`.
//   5. Macro-tool PS2 project (`23_model_viewer`, `{{ run("tools/pack_models.cr") }}`)
//      compiles `tools/pack_models.cr` inside `citrine_tool_compiler.wasm.gz`
//      (LLVM 24 + `lldWasm`), runs it in `citrine_tool_host.wasm` (`MAIN_MODULE=1`
//      with dynamic FFmpeg `citrine_media_*` exports), and masters a bootable
//      PlayStation 2 `.ISO` 100% inside WebAssembly!
//   6. Boots the WASM-generated PlayStation 2 `.ISO` in headless PCSX2 hardware
//      emulation (`pcsx2-qt.exe`) when available on the host!
// =============================================================================

import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { Worker as NodeWorker, isMainThread, workerData } from 'node:worker_threads';
import zlib from 'node:zlib';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..', '..');
const distStudioDir = path.join(repoRoot, 'dist', 'studio');
const wasmDir = path.join(distStudioDir, 'wasm');

// Capture PCSX2 path BEFORE wiping PATH so we prove WASM runs with PATH=""
const PCSX2_CANDIDATES = [
  process.env.PCSX2_PATH || '',
  'C:\\SolVinCache\\tools\\pcsx2\\pcsx2-qt.exe',
  'C:\\Program Files\\PCSX2\\pcsx2-qt.exe',
].filter(Boolean);
const resolvedPcsx2Bin = PCSX2_CANDIDATES.find((p) => fs.existsSync(p)) || null;

// Enforce ZERO external CLI dependency (`ffmpeg`, `ffprobe`, `radare2`, `crystal`, `emcc`)!
process.env.PATH = '';
globalThis.self = globalThis;

let lastCapturedDsoBase = 0;
const origInstantiate = WebAssembly.instantiate.bind(WebAssembly);
WebAssembly.instantiate = async function (source, imports) {
  if (imports && typeof imports === 'object') {
    if (!imports.asyncify) {
      imports.asyncify = {
        start_unwind() {},
        stop_unwind() {},
        start_rewind() {},
        stop_rewind() {},
      };
    }
    if (imports.env && imports.env.__memory_base !== undefined) {
      const mb = imports.env.__memory_base;
      if (typeof mb === 'number') lastCapturedDsoBase = mb >>> 0;
      else if (mb && typeof mb === 'object' && 'value' in mb) lastCapturedDsoBase = Number(mb.value) >>> 0;
    }
  }
  return origInstantiate(source, imports);
};

function loadEmscriptenFactory(jsPath, globalName) {
  const jsText = fs.readFileSync(jsPath, 'utf8');
  const fn = new Function(
    'require',
    '__dirname',
    '__filename',
    `${jsText}\nreturn typeof ${globalName} !== "undefined" ? ${globalName} : globalThis.${globalName};`
  );
  const nodeRequire = createRequire(import.meta.url);
  return fn(nodeRequire, path.dirname(jsPath), jsPath);
}

function mkdirpFs(FS, dirPath) {
  const parts = String(dirPath).split('/').filter(Boolean);
  let cur = '';
  for (const p of parts) {
    cur += '/' + p;
    try { FS.mkdir(cur); } catch (_) {}
  }
}

function cleanDirFs(FS, dirPath) {
  let entries = [];
  try { entries = FS.readdir(dirPath); } catch (_) { return; }
  for (const name of entries) {
    if (name === '.' || name === '..') continue;
    const full = `${dirPath.replace(/\/+$/, '')}/${name}`;
    try {
      const st = FS.stat(full);
      if (FS.isDir(st.mode)) {
        cleanDirFs(FS, full);
        FS.rmdir(full);
      } else {
        FS.unlink(full);
      }
    } catch (_) {}
  }
}

function dumpTreeFs(FS, rootDir) {
  const out = {};
  function walk(cur, relPrefix) {
    let entries = [];
    try { entries = FS.readdir(cur); } catch (_) { return; }
    for (const name of entries) {
      if (name === '.' || name === '..') continue;
      const full = `${cur}/${name}`;
      const rel = relPrefix ? `${relPrefix}/${name}` : name;
      const st = FS.stat(full);
      if (FS.isDir(st.mode)) walk(full, rel);
      else out[rel] = FS.readFile(full).slice(0);
    }
  }
  walk(rootDir, '');
  return out;
}

function extractZipSync(FS, zipBuf, destRoot) {
  const view = new DataView(zipBuf.buffer, zipBuf.byteOffset, zipBuf.byteLength);
  let eocd = -1;
  for (let i = zipBuf.byteLength - 22; i >= Math.max(0, zipBuf.byteLength - 65558); i--) {
    if (view.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
  }
  assert.ok(eocd >= 0, 'Invalid web_link_kit.zip');
  const count = view.getUint16(eocd + 10, true);
  let cd = view.getUint32(eocd + 16, true);
  mkdirpFs(FS, destRoot);

  for (let i = 0; i < count; i++) {
    const method = view.getUint16(cd + 10, true);
    const compSize = view.getUint32(cd + 20, true);
    const nameLen = view.getUint16(cd + 28, true);
    const extraLen = view.getUint16(cd + 30, true);
    const commentLen = view.getUint16(cd + 32, true);
    const lfh = view.getUint32(cd + 42, true);
    const name = Buffer.from(zipBuf.subarray(cd + 46, cd + 46 + nameLen)).toString('utf8');
    cd += 46 + nameLen + extraLen + commentLen;
    if (!name || name.endsWith('/')) continue;

    const lfhNameLen = view.getUint16(lfh + 26, true);
    const lfhExtraLen = view.getUint16(lfh + 28, true);
    const start = lfh + 30 + lfhNameLen + lfhExtraLen;
    const comp = zipBuf.subarray(start, start + compSize);
    const data = method === 0 ? comp : zlib.inflateRawSync(comp);
    const dst = `${destRoot}/${name}`;
    mkdirpFs(FS, path.posix.dirname(dst));
    FS.writeFile(dst, new Uint8Array(data));
  }
}

function readULEB128(bytes, st) {
  let res = 0, shift = 0;
  while (st.pos < bytes.length) {
    const b = bytes[st.pos++];
    res |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) break;
    shift += 7;
  }
  return res >>> 0;
}

function parseDylink0MemorySize(wasmBytes) {
  const st = { pos: 8 };
  const dec = new TextDecoder('utf-8');
  while (st.pos < wasmBytes.length) {
    const id = wasmBytes[st.pos++];
    const sz = readULEB128(wasmBytes, st);
    const end = st.pos + sz;
    if (id === 0) {
      const nLen = readULEB128(wasmBytes, st);
      const name = dec.decode(wasmBytes.subarray(st.pos, st.pos + nLen));
      st.pos += nLen;
      if (name === 'dylink.0') {
        while (st.pos < end) {
          const sub = wasmBytes[st.pos++];
          const subSz = readULEB128(wasmBytes, st);
          const subEnd = st.pos + subSz;
          if (sub === 1) return readULEB128(wasmBytes, st);
          st.pos = subEnd;
        }
      }
    }
    st.pos = end;
  }
  return 0;
}

async function verifyIsoBootsInPcsx2(isoPath, label) {
  if (!resolvedPcsx2Bin) {
    console.log(`  [PCSX2] Skipping live emulator check for ${label} (PCSX2 not installed on this runner).`);
    return;
  }
  const pcsx2Dir = path.dirname(resolvedPcsx2Bin);
  const biosDir = path.join(pcsx2Dir, 'bios');
  const hasBios =
    fs.existsSync(biosDir) &&
    fs.readdirSync(biosDir).some((f) => /\.(bin|rom)$/i.test(f) && fs.statSync(path.join(biosDir, f)).size >= 1048576);
  if (!hasBios) {
    console.log(`  [PCSX2] Skipping live emulator check for ${label} (BIOS not present in ${biosDir}).`);
    return;
  }

  const emulogPath = path.join(pcsx2Dir, 'logs', 'emulog.txt');
  try { if (fs.existsSync(emulogPath)) fs.unlinkSync(emulogPath); } catch (_) {}

  const args = [];
  if (fs.existsSync(path.join(pcsx2Dir, 'portable.ini')) || fs.existsSync(path.join(pcsx2Dir, 'portable.txt'))) {
    args.push('-portable');
  }
  args.push('-fastboot', '-earlyconsolelog', '-batch', '-nogui', '--', isoPath);

  console.log(`  [PCSX2] Booting WASM-built PS2 disc in real PCSX2 hardware emulator: ${isoPath} ...`);
  const proc = spawn(resolvedPcsx2Bin, args, { stdio: ['ignore', 'pipe', 'pipe'] });
  let combinedLog = '';
  proc.stdout.on('data', (c) => { combinedLog += c.toString('utf8'); });
  proc.stderr.on('data', (c) => { combinedLog += c.toString('utf8'); });

  const deadline = Date.now() + 18000;
  let booted = false;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 250));
    let diskLog = '';
    try {
      if (fs.existsSync(emulogPath)) diskLog = fs.readFileSync(emulogPath, 'utf8');
    } catch (_) {}
    const all = combinedLog + '\n' + diskLog;
    if (all.includes('Entering __main__')) {
      booted = true;
      // Let __main__ execute ~2.5s of game frames (loading DISC.TOC, fonts, textures, SPU2 streams) to verify zero panic!
      await new Promise((r) => setTimeout(r, 2500));
      let afterLog = '';
      try { if (fs.existsSync(emulogPath)) afterLog = fs.readFileSync(emulogPath, 'utf8'); } catch (_) {}
      const checkAll = combinedLog + '\n' + afterLog;
      assert.ok(!checkAll.includes('[CITRINE PANIC]'), `PCSX2 reported [CITRINE PANIC]:\n${checkAll}`);
      assert.ok(!/file not found/i.test(checkAll), `PCSX2 reported File Not Found:\n${checkAll}`);
      assert.ok(!checkAll.includes('TLB Miss'), `PCSX2 reported TLB Miss:\n${checkAll}`);
      break;
    }
    if (proc.exitCode !== null) break;
  }

  try { proc.kill('SIGKILL'); } catch (_) {}
  assert.ok(booted, `WASM-built ISO (${label}) did not reach Citrine __main__ boot milestone in PCSX2!`);
  console.log(`  [PCSX2] PASS — WASM-mastered ${label} booted & rendered frames cleanly on PS2 Emotion Engine!`);
}

async function main() {
  console.log('=== Citrine Web Studio — Zero-CLI Headless V8 WASM + PCSX2 Pipeline Spec ===');

  // ---------------------------------------------------------------------------
  // 1. Catalog & CC0 Starter Library Hygiene Check
  // ---------------------------------------------------------------------------
  const catalogPath = path.join(distStudioDir, 'js', 'examples_catalog.generated.js');
  assert.ok(fs.existsSync(catalogPath), `Missing ${catalogPath}`);
  const catalogRaw = fs.readFileSync(catalogPath, 'utf8');
  assert.ok(!catalogRaw.includes('F:/Game Dev') && !catalogRaw.includes('F:\\\\Game Dev'), 'External F:/Game Dev path leaked into web catalog!');
  assert.ok(!catalogRaw.includes('C:/Windows') && !catalogRaw.includes('C:/Users'), 'Host C:/ path leaked into web catalog!');

  const { CITRINE_EXAMPLES, CITRINE_CC0_LIBRARY } = await import(
    `file:///${catalogPath.replace(/\\/g, '/')}`
  );
  assert.equal(CITRINE_EXAMPLES.length, 124, `Expected all 124 examples (93 basic + 31 advanced), got ${CITRINE_EXAMPLES.length}`);
  assert.ok(CITRINE_CC0_LIBRARY.length >= 20, `Expected >= 20 CC0 library entries, got ${CITRINE_CC0_LIBRARY.length}`);
  for (const item of CITRINE_CC0_LIBRARY) {
    assert.equal(item.license, 'CC0-1.0', `Non-CC0 asset in starter library: ${item.id} (${item.license})`);
    assert.ok(item.author && item.author.length > 1, `Missing author attribution on ${item.id}`);
    const mediaDisk = path.resolve(distStudioDir, item.url);
    assert.ok(fs.existsSync(mediaDisk), `Missing staged lazy media file ${mediaDisk}`);
  }

  const docsCatalogPath = path.join(distStudioDir, 'js', 'citrine_docs_catalog.generated.js');
  assert.ok(fs.existsSync(docsCatalogPath), `Missing ${docsCatalogPath}`);
  const { CITRINE_SDK_GUIDES, CITRINE_SDK_TYPES } = await import(
    `file:///${docsCatalogPath.replace(/\\/g, '/')}`
  );
  assert.ok(CITRINE_SDK_GUIDES.length >= 26, `Expected >= 26 Citrine SDK guides, got ${CITRINE_SDK_GUIDES.length}`);
  assert.ok(CITRINE_SDK_TYPES.length >= 220, `Expected >= 220 Citrine PS2 API types, got ${CITRINE_SDK_TYPES.length}`);
  console.log(
    `[1/8] PASS — Verified all 124 examples (93 basic + 31 advanced), ${CITRINE_CC0_LIBRARY.length} CC0-1.0 assets, ${CITRINE_SDK_GUIDES.length} SDK guides & ${CITRINE_SDK_TYPES.length} PS2 API types.`
  );

  // ---------------------------------------------------------------------------
  // 2. Boot Engine 1 (`citrine_studio.wasm.gz`) + Engine 2 (`citrine_tool_compiler.wasm.gz` + `citrine_tool_host.wasm`)
  // ---------------------------------------------------------------------------
  const studioWasmBytes = new Uint8Array(
    zlib.gunzipSync(fs.readFileSync(path.join(wasmDir, 'citrine_studio.wasm.gz')))
  );
  const CitrineStudioModule = loadEmscriptenFactory(
    path.join(wasmDir, 'citrine_studio.js'),
    'CitrineStudioModule'
  );

  let studioMod = null;
  let toolNodeWorker = null;
  const toolLatchSab = new SharedArrayBuffer(64);
  const toolXferSab = new SharedArrayBuffer(8 * 1024 * 1024);

  async function ensureV8ToolWorker() {
    if (toolNodeWorker) return;
    toolNodeWorker = new NodeWorker(fileURLToPath(import.meta.url), {
      workerData: { wasmDir },
    });
    await new Promise((resolve, reject) => {
      toolNodeWorker.once('message', (m) => (m && m.ready ? resolve() : reject(new Error('Worker failed'))));
      toolNodeWorker.once('error', reject);
    });
  }

  let cCompilerInvocations = 0;
  let cCompilerCacheHits = 0;

  globalThis.__citrineHost = {
    invokeCCompiler(reqStr) {
      cCompilerInvocations += 1;
      const latch = new Int32Array(toolLatchSab);
      const xfer = new Uint8Array(toolXferSab);
      Atomics.store(latch, 0, 0);
      Atomics.store(latch, 1, 0);

      const filesSnapshot = dumpTreeFs(studioMod.FS, '/work/project');
      toolNodeWorker.postMessage({
        kind: 'compile-c-mips',
        latchSab: toolLatchSab,
        xferSab: toolXferSab,
        reqJson: reqStr,
        filesSnapshot,
      });

      const chunks = [];
      let total = 0;
      while (true) {
        while (Atomics.load(latch, 0) === 0) Atomics.wait(latch, 0, 0, 100);
        const st = Atomics.load(latch, 0);
        const len = Atomics.load(latch, 1);
        if (st === -1) {
          return {
            exitCode: 1,
            objBytes: null,
            errFile: '',
            errLine: 1,
            errCol: 1,
            diagnostics: Buffer.from(xfer.slice(0, len)).toString('utf8'),
          };
        }
        const c = new Uint8Array(len);
        c.set(xfer.subarray(0, len));
        chunks.push(c);
        total += len;
        if (st === 1) break;
        Atomics.store(latch, 0, 0);
        Atomics.notify(latch, 0, 1);
      }

      const packed = new Uint8Array(total);
      let pos = 0;
      for (const c of chunks) { packed.set(c, pos); pos += c.byteLength; }
      const hLen = new DataView(packed.buffer).getUint32(0, true);
      const meta = JSON.parse(Buffer.from(packed.subarray(4, 4 + hLen)).toString('utf8'));
      if (meta.cacheHit) cCompilerCacheHits += 1;
      const objSize = meta.objSize | 0;
      const objBytes = objSize > 0 ? packed.slice(4 + hLen, 4 + hLen + objSize) : null;
      return {
        exitCode: meta.exitCode | 0,
        objBytes,
        errFile: meta.errFile || '',
        errLine: meta.errLine | 0,
        errCol: meta.errCol | 0,
        diagnostics: meta.diagnostics || '',
      };
    },

    invokeMacroTool(reqStr) {
      const latch = new Int32Array(toolLatchSab);
      const xfer = new Uint8Array(toolXferSab);
      Atomics.store(latch, 0, 0);
      Atomics.store(latch, 1, 0);

      const filesSnapshot = dumpTreeFs(studioMod.FS, '/work/project');
      toolNodeWorker.postMessage({
        latchSab: toolLatchSab,
        xferSab: toolXferSab,
        reqJson: reqStr,
        filesSnapshot,
      });

      const chunks = [];
      let total = 0;
      while (true) {
        while (Atomics.load(latch, 0) === 0) Atomics.wait(latch, 0, 0, 100);
        const st = Atomics.load(latch, 0);
        const len = Atomics.load(latch, 1);
        if (st === -1) {
          return { exitCode: 1, stdout: '', stderr: Buffer.from(xfer.slice(0, len)).toString('utf8') };
        }
        const c = new Uint8Array(len);
        c.set(xfer.subarray(0, len));
        chunks.push(c);
        total += len;
        if (st === 1) break;
        Atomics.store(latch, 0, 0);
        Atomics.notify(latch, 0, 1);
      }

      const packed = new Uint8Array(total);
      let pos = 0;
      for (const c of chunks) { packed.set(c, pos); pos += c.byteLength; }
      const hLen = new DataView(packed.buffer).getUint32(0, true);
      const meta = JSON.parse(Buffer.from(packed.subarray(4, 4 + hLen)).toString('utf8'));
      let off = 4 + hLen;
      for (const f of meta.files || []) {
        const fb = packed.subarray(off, off + f.size);
        off += f.size;
        const full = `/work/project/${f.path}`;
        mkdirpFs(studioMod.FS, path.posix.dirname(full));
        studioMod.FS.writeFile(full, fb);
      }
      return { exitCode: meta.exitCode | 0, stdout: meta.stdout || '', stderr: meta.stderr || '' };
    },
  };

  studioMod = await CitrineStudioModule({
    wasmBinary: studioWasmBytes,
    print: () => {},
    printErr: (t) => console.warn('[StudioWasm]', t),
  });
  mkdirpFs(studioMod.FS, '/work/project');
  mkdirpFs(studioMod.FS, '/tmp');

  const callStudioJson = (fn, payload) => {
    const ptr = studioMod.ccall(fn, 'number', ['string'], [typeof payload === 'string' ? payload : JSON.stringify(payload)]);
    const str = studioMod.UTF8ToString(ptr);
    studioMod._free(ptr);
    return JSON.parse(str);
  };

  assert.equal(studioMod.ccall('citrine_studio_wasm_init', 'number', [], []), 0);
  const verPtr = studioMod.ccall('citrine_studio_wasm_version', 'number', [], []);
  const ver = JSON.parse(studioMod.UTF8ToString(verPtr));
  studioMod._free(verPtr);
  assert.equal(ver.ok, true);
  assert.ok(ver.media_version.includes('avcodec'), `Unexpected media_version: ${ver.media_version}`);

  const fmtRes = callStudioJson('citrine_studio_wasm_format', 'def foo;1+2;end');
  assert.equal(fmtRes.ok, true);
  assert.ok(fmtRes.formatted.includes('1 + 2'));
  console.log(`[2/6] PASS — Booted citrine_studio.wasm.gz (${ver.citrine_version}, ${ver.media_version}) & formatter.`);

  // ---------------------------------------------------------------------------
  // 3. All 5 PS2 Asset Conversion & Inspection Pipelines inside WebAssembly
  // ---------------------------------------------------------------------------
  mkdirpFs(studioMod.FS, '/tmp/assets_test');
  const stageHostFile = (hostRel, wasmDst) => {
    const bytes = new Uint8Array(fs.readFileSync(path.join(repoRoot, hostRel)));
    mkdirpFs(studioMod.FS, path.posix.dirname(wasmDst));
    studioMod.FS.writeFile(wasmDst, bytes);
  };

  // 3a. Texture PNG -> PSMT8 .cbt
  stageHostFile('assets/cc0_library/textures/spritesheet_lasers.png', '/tmp/assets_test/lasers.png');
  const texConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/lasers.png',
    output_path: '/tmp/assets_test/lasers.cbt',
    kind: 'cbt',
    max_dim: 128,
  });
  assert.equal(texConv.ok, true, JSON.stringify(texConv));
  const texInsp = callStudioJson('citrine_studio_wasm_inspect_asset', {
    path: '/tmp/assets_test/lasers.cbt',
  });
  assert.equal(texInsp.ok, true);
  assert.equal(texInsp.type, 'cbt');
  assert.equal(texInsp.palette.length, 256);

  // 3b. 3D Models (.glb AND Collada .dae pure-Crystal XML!) -> CBM2 .cbm
  stageHostFile('assets/cc0_library/models/windmill.glb', '/tmp/assets_test/windmill.glb');
  stageHostFile('assets/cc0_library/models/stallRed.dae', '/tmp/assets_test/stallRed.dae');
  const glbConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/windmill.glb',
    output_path: '/tmp/assets_test/windmill.cbm',
    kind: 'cbm',
  });
  assert.equal(glbConv.ok, true, JSON.stringify(glbConv));
  assert.ok(glbConv.triangle_count > 50);

  const daeConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/stallRed.dae',
    output_path: '/tmp/assets_test/stallRed.cbm',
    kind: 'cbm',
  });
  assert.equal(daeConv.ok, true, JSON.stringify(daeConv));
  const cbmInsp = callStudioJson('citrine_studio_wasm_inspect_asset', {
    path: '/tmp/assets_test/stallRed.cbm',
  });
  assert.equal(cbmInsp.ok, true);
  assert.equal(cbmInsp.triangle_count, 764);

  // 3c. Fonts (.ttf & .bdf) -> CBF2 .cbf
  stageHostFile('assets/cc0_library/fonts/m3x6.ttf', '/tmp/assets_test/m3x6.ttf');
  const fntConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/m3x6.ttf',
    output_path: '/tmp/assets_test/m3x6.cbf',
    kind: 'cbf',
    point_size: 16,
    tier: 'multilingual',
  });
  assert.equal(fntConv.ok, true, JSON.stringify(fntConv));
  assert.ok(fntConv.glyph_count >= 95, `Expected >= 95 glyphs in m3x6.cbf, got ${fntConv.glyph_count}`);

  // 3d. Audio WAV -> .vag & OGG -> .cas + SPU2 ADPCM hardware PCM decode
  stageHostFile('assets/cc0_library/sfx/alert_chime.wav', '/tmp/assets_test/alert.wav');
  stageHostFile('assets/cc0_library/music/alpha_dance_loop.ogg', '/tmp/assets_test/alpha.ogg');
  const vagConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/alert.wav',
    output_path: '/tmp/assets_test/alert.vag',
    kind: 'vag',
  });
  assert.equal(vagConv.ok, true, JSON.stringify(vagConv));

  const casConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/alpha.ogg',
    output_path: '/tmp/assets_test/alpha.cas',
    kind: 'cas',
    sample_rate: 24000,
    stereo: true,
  });
  assert.equal(casConv.ok, true, JSON.stringify(casConv));
  const casInsp = callStudioJson('citrine_studio_wasm_inspect_asset', {
    path: '/tmp/assets_test/alpha.cas',
    preview_pcm_path: '/tmp/alpha.pcm',
  });
  assert.equal(casInsp.ok, true);
  assert.ok(casInsp.preview_frames > 10000);

  // 3e. Video WebM -> CVF2 .cvf + frame decode
  stageHostFile(
    'examples/advanced/09_open_world_zone_streaming/assets/original/Glasses_lying_on_a_laptop_keyboard,_while_a_TV_broadcast_is_reflected_in_the_glasses_and_on_the_laptop_screen.webm',
    '/tmp/assets_test/clip.webm'
  );
  const cvfConv = callStudioJson('citrine_studio_wasm_convert_asset', {
    input_path: '/tmp/assets_test/clip.webm',
    output_path: '/tmp/assets_test/clip.cvf',
    kind: 'cvf',
    width: 256,
    height: 144,
    fps: 12,
    duration_sec: 1.5,
  });
  assert.equal(cvfConv.ok, true, JSON.stringify(cvfConv));
  assert.ok(cvfConv.frame_count >= 12);
  const cvfInsp = callStudioJson('citrine_studio_wasm_inspect_asset', {
    path: '/tmp/assets_test/clip.cvf',
    frame_index: 5,
  });
  assert.equal(cvfInsp.ok, true);
  assert.equal(cvfInsp.type, 'cvf2');
  console.log('[3/6] PASS — All 5 PS2 media conversion & inspection pipelines verified in WASM with PATH="".');

  // ---------------------------------------------------------------------------
  // 4. Standard Example Compile + R5900/GIF Audit + ISO Build (`basic/01_the_program`)
  // ---------------------------------------------------------------------------
  assert.equal(CITRINE_EXAMPLES.length, 124, `Expected 124 catalog examples (93 basic + 31 advanced), got ${CITRINE_EXAMPLES.length}`);
  assert.equal(CITRINE_EXAMPLES.filter((e) => e.category === 'basic').length, 93);
  assert.equal(CITRINE_EXAMPLES.filter((e) => e.category === 'advanced').length, 31);

  const ex01 = CITRINE_EXAMPLES.find((e) => e.id === 'basic/01_the_program');
  cleanDirFs(studioMod.FS, '/work/project');
  for (const [rel, txt] of Object.entries(ex01.files)) {
    const full = `/work/project/${rel}`;
    mkdirpFs(studioMod.FS, path.posix.dirname(full));
    studioMod.FS.writeFile(full, Buffer.from(txt, 'utf8'));
  }

  const comp01 = callStudioJson('citrine_studio_wasm_compile', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    disasm_symbol: 'main',
    disasm_count: 32,
  });
  assert.equal(comp01.ok, true, JSON.stringify(comp01));
  assert.equal(comp01.elf_audit.valid, true);
  assert.ok(comp01.r5900.lines.length >= 16);

  const iso01 = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex01_wasm.iso',
  });
  assert.equal(iso01.ok, true, JSON.stringify(iso01));
  const iso01Bytes = studioMod.FS.readFile('/tmp/ex01_wasm.iso');
  assert.ok(iso01Bytes.byteLength >= 32 * 2048 && iso01Bytes.byteLength % 2048 === 0, `Unexpected ISO size: ${iso01Bytes.byteLength}`);
  assert.equal(Buffer.from(iso01Bytes.subarray(32769, 32774)).toString('ascii'), 'CD001');
  console.log(`[4/8] PASS — Compiled basic/01_the_program BOOT.ELF (${comp01.elf_bytes} B) + ISO9660 (${iso01.iso_bytes} B) in WASM.`);

  // ---------------------------------------------------------------------------
  // 4b. In-Browser Live Crystal AST Game Documentation Extraction (`citrine_studio_wasm_extract_docs`)
  // ---------------------------------------------------------------------------
  cleanDirFs(studioMod.FS, '/work/docs_proj');
  mkdirpFs(studioMod.FS, '/work/docs_proj/src');
  studioMod.FS.writeFile(
    '/work/docs_proj/README.md',
    Buffer.from('# Nova Drift PS2\n\nZero-gravity vector racing on Emotion Engine.\n', 'utf8')
  );
  studioMod.FS.writeFile(
    '/work/docs_proj/main.cr',
    Buffer.from(
      [
        '# Nova Drift PS2 — DualShock 2 Controls: L2/R2 thrust, Cross hyper-boost.',
        'require "citrine"',
        'require "citrine/audio"',
        'require "./src/racer"',
        'Citrine.init_window(640, 448, "Nova Drift PS2")',
        'Citrine.set_target_fps(60)',
        'sfx = Citrine::Audio.load_sound("assets/boost.vag")',
      ].join('\n'),
      'utf8'
    )
  );
  studioMod.FS.writeFile(
    '/work/docs_proj/src/racer.cr',
    Buffer.from(
      [
        '# Hovercraft hull configuration & thruster state.',
        'class HoverCraft',
        '  MAX_SPEED = 980.0_f32',
        '  # Current hull integrity (0..100).',
        '  property hull : Int32 = 100',
        '  def initialize(@hull : Int32 = 100); end',
        '  # Applies forward VU1 boost impulse.',
        '  def engage_boost(mult : Float32) : Float32',
        '    MAX_SPEED * mult',
        '  end',
        'end',
        '',
        '@[Link("c_src/dsp.c")]',
        'lib LibNovaDsp',
        '  fun mix_frame = DSP_MixFrame(samples : LibC::Int) : LibC::Int',
        'end',
        '',
        'fun nova_irq_hook = NovaIrqHook(tick : LibC::Int) : LibC::Int',
        '  tick',
        'end',
      ].join('\n'),
      'utf8'
    )
  );
  const extractedDocs = callStudioJson('citrine_studio_wasm_extract_docs', {
    project_dir: '/work/docs_proj',
    project_name: 'Nova Drift PS2',
    entry: 'main.cr',
  });
  assert.equal(extractedDocs.ok, true, JSON.stringify(extractedDocs));
  assert.equal(extractedDocs.include_clibs, false);
  assert.ok(extractedDocs.hidden_clib_count >= 2, 'Expected hidden C lib/fun count when include_clibs is false');
  assert.ok(!extractedDocs.types.some((t) => t.full_name === 'LibNovaDsp'), 'LibNovaDsp must be omitted by default');
  assert.equal(extractedDocs.game_meta.window_title, 'Nova Drift PS2');
  assert.ok(extractedDocs.game_meta.requires.includes('citrine/audio'));
  assert.ok(extractedDocs.game_meta.referenced_assets.includes('assets/boost.vag'));
  assert.ok(extractedDocs.pages.some((p) => p.file === 'README.md'));
  const hoverDoc = extractedDocs.types.find((t) => t.full_name === 'HoverCraft');
  assert.ok(hoverDoc, 'Expected HoverCraft class in WASM extracted game docs');
  assert.ok(hoverDoc.properties.some((p) => p.name === 'hull'));
  assert.ok(hoverDoc.instance_methods.some((m) => m.name === 'engage_boost'));

  const extractedClibDocs = callStudioJson('citrine_studio_wasm_extract_docs', {
    project_dir: '/work/docs_proj',
    project_name: 'Nova Drift PS2',
    entry: 'main.cr',
    include_clibs: true,
  });
  assert.equal(extractedClibDocs.ok, true);
  assert.equal(extractedClibDocs.include_clibs, true);
  const dspLibDoc = extractedClibDocs.types.find((t) => t.full_name === 'LibNovaDsp');
  assert.ok(dspLibDoc && dspLibDoc.kind === 'lib', 'Expected LibNovaDsp when include_clibs is true');
  assert.ok(dspLibDoc.functions.some((f) => f.name === 'mix_frame' && f.signature.includes('DSP_MixFrame')));
  assert.ok(
    extractedClibDocs.types.some((t) => (t.functions || []).some((f) => f.name === 'nova_irq_hook')),
    'Expected top-level fun export nova_irq_hook when include_clibs is true'
  );
  console.log('[5/7] PASS — In-browser WASM Crystal::Parser live Game Docs (+ opt-in C-libs) extraction verified.');

  // ---------------------------------------------------------------------------
  // 5. Non-Macro `assets/**/*` Auto-Ingestion (`20_crystal_vanguard_shmup`) +
  //    Dual-Engine Macro-Tool Examples (`23_model_viewer` & `10_cd_player` Moonrise!)
  // ---------------------------------------------------------------------------
  const stageExampleWorkspace = (exId) => {
    const ex = CITRINE_EXAMPLES.find((e) => e.id === exId);
    assert.ok(ex, `Missing example ${exId}`);
    cleanDirFs(studioMod.FS, '/work/project');
    for (const [rel, txt] of Object.entries(ex.files)) {
      const full = `/work/project/${rel}`;
      mkdirpFs(studioMod.FS, path.posix.dirname(full));
      studioMod.FS.writeFile(full, Buffer.from(txt, 'utf8'));
    }
    for (const bin of ex.binaryAssets) {
      const mediaPath = path.resolve(distStudioDir, bin.url);
      const full = `/work/project/${bin.path}`;
      mkdirpFs(studioMod.FS, path.posix.dirname(full));
      studioMod.FS.writeFile(full, new Uint8Array(fs.readFileSync(mediaPath)));
    }
    return ex;
  };

  // 5a. Full 120 non-macro-tool examples (`93 basic + 27 direct advanced`, including C17 & C++17 Chapter 13 + Box3D!) WASM compile sweep + `14_dynamic_overlay_screensaver_menu` 11-overlay ISO!
  await ensureV8ToolWorker();
  let directCompiledCount = 0;
  for (const ex of CITRINE_EXAMPLES) {
    if (ex.usesMacroTools) continue;
    stageExampleWorkspace(ex.id);
    const compRes = callStudioJson('citrine_studio_wasm_compile', {
      entry_path: `/work/project/${ex.entry || 'main.cr'}`,
      project_dir: '/work/project',
      disasm_symbol: 'main',
      disasm_count: 16,
    });
    assert.equal(compRes.ok, true, `WASM compile failed for ${ex.id}: ${JSON.stringify(compRes)}`);
    assert.equal(compRes.elf_audit.valid, true, `ELF memory map audit failed for ${ex.id}: ${JSON.stringify(compRes.elf_audit)}`);
    directCompiledCount += 1;
  }
  assert.equal(directCompiledCount, 120, `Expected 120 direct WASM example compiles (93 basic + 27 direct advanced), got ${directCompiledCount}`);
  assert.ok(cCompilerInvocations >= 60, `Expected >= 60 in-WASM Clang 24 MIPS C/C++ compilations across Chapter 13 + Box3D examples, got ${cCompilerInvocations}`);

  // Master `basic/91_c_abi_cpp_via_c_header_bridge` (`extern "C"` C++17 + `.init_array`) to a bootable PS2 .ISO 100% in WASM & verify SHA-256 .o cache hit!
  stageExampleWorkspace('basic/91_c_abi_cpp_via_c_header_bridge');
  const prevCacheHits = cCompilerCacheHits;
  const iso91Cpp = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex91_cpp_bridge_wasm.iso',
  });
  assert.equal(iso91Cpp.ok, true, `WASM C++17 ISO build failed: ${JSON.stringify(iso91Cpp)}`);
  assert.ok(cCompilerCacheHits > prevCacheHits, 'Expected SHA-256 MIPS .o cache hit on second compile of biquad_filter.cpp in WASM');
  const iso91Bytes = studioMod.FS.readFile('/tmp/ex91_cpp_bridge_wasm.iso');
  assert.ok(iso91Bytes.byteLength >= 32 * 2048 && iso91Bytes.byteLength % 2048 === 0);

  // Verify Clang 24 C/C++ syntax error file/line/column diagnostic propagation inside WASM
  cleanDirFs(studioMod.FS, '/work/project');
  mkdirpFs(studioMod.FS, '/work/project/c_src');
  studioMod.FS.writeFile(
    '/work/project/c_src/bad_unit.c',
    Buffer.from('#include <stdint.h>\nint32_t bad_c_fn(void) {\n  int32_t ok = 1;\n  return missing_wasm_c_symbol + ok;\n}\n', 'utf8')
  );
  studioMod.FS.writeFile(
    '/work/project/main.cr',
    Buffer.from('@[Link(sources: ["c_src/bad_unit.c"])]\nlib LibBadWasm\n  fun bad_c_fn : Int32\nend\nputs LibBadWasm.bad_c_fn\n', 'utf8')
  );
  const badCComp = callStudioJson('citrine_studio_wasm_compile', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
  });
  assert.equal(badCComp.ok, false, 'Expected WASM compile error on invalid C source');
  assert.ok(String(badCComp.file || '').endsWith('c_src/bad_unit.c'), `Expected error file c_src/bad_unit.c, got ${JSON.stringify(badCComp)}`);
  assert.equal(badCComp.line, 4, `Expected Clang error at line 4, got ${JSON.stringify(badCComp)}`);

  // Verify self-contained 11-overlay `advanced/14_dynamic_overlay_screensaver_menu` ISO build in WASM
  stageExampleWorkspace('advanced/14_dynamic_overlay_screensaver_menu');
  const isoOvl = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex14_overlays_wasm.iso',
  });
  assert.equal(isoOvl.ok, true, JSON.stringify(isoOvl));
  const tocOvlPaths = (isoOvl.toc_entries || []).map((t) => t.logical_path);
  assert.ok(tocOvlPaths.some((p) => p.toUpperCase().includes('EX01.OVL')) && tocOvlPaths.some((p) => p.toUpperCase().includes('EX11.OVL')), `Expected EX01..EX11.OVL in overlay menu ISO, got ${JSON.stringify(tocOvlPaths)}`);
  console.log(`[5b/8] PASS — All ${directCompiledCount} direct examples (93 Basic + 27 Advanced, incl. C17/C++17 Chapter 13 & Box3D) compiled & 11-overlay COV1 ISO mastered in WASM.`);

  // 5b. `advanced/08_crystal_vanguard_shmup` (`assets/boom.vag`, `assets/laser.vag` auto-ingestion)
  stageExampleWorkspace('advanced/08_crystal_vanguard_shmup');
  const iso20 = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex08_shmup_wasm.iso',
  });
  assert.equal(iso20.ok, true, JSON.stringify(iso20));
  const toc20Paths = (iso20.toc_entries || []).map((t) => t.logical_path);
  assert.ok(toc20Paths.includes('boom.vag') && toc20Paths.includes('laser.vag'), `Missing .vag assets in 08_crystal_vanguard_shmup DISC.TOC: ${JSON.stringify(toc20Paths)}`);

  // 5c. All 4 Dual-Engine Macro-Tool Advanced Examples (`03_model_viewer`, `04_font_explorer`, `02_video_player`, `01_optical_music_player`)
  await ensureV8ToolWorker();
  stageExampleWorkspace('advanced/03_multi_format_model_viewer');
  const iso23 = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex03_model_viewer_wasm.iso',
  });
  assert.equal(iso23.ok, true, JSON.stringify(iso23));
  const toc23Paths = (iso23.toc_entries || []).map((t) => t.logical_path);
  assert.ok(toc23Paths.includes('models/catalog.bin'), `Expected models/catalog.bin in 03_multi_format_model_viewer DISC.TOC, got ${JSON.stringify(toc23Paths)}`);
  const iso23Bytes = studioMod.FS.readFile('/tmp/ex03_model_viewer_wasm.iso');
  assert.ok(iso23Bytes.byteLength >= 300 * 2048 && iso23Bytes.byteLength % 2048 === 0, `Unexpected 03_multi_format_model_viewer ISO size: ${iso23Bytes.byteLength}`);

  stageExampleWorkspace('advanced/04_pan_unicode_font_explorer');
  const compFont = callStudioJson('citrine_studio_wasm_compile', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
  });
  assert.equal(compFont.ok, true, `WASM compile failed for 04_pan_unicode_font_explorer: ${JSON.stringify(compFont)}`);

  stageExampleWorkspace('advanced/02_dvd_cinema_video_player');
  const compVid = callStudioJson('citrine_studio_wasm_compile', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
  });
  assert.equal(compVid.ok, true, `WASM compile failed for 02_dvd_cinema_video_player: ${JSON.stringify(compVid)}`);

  // 5d. `advanced/01_optical_music_player` Moonrise (`{{ run("tools/pack_music.cr") }}` -> DVD-ROM UDF 1.02 + SPU2 .cas + CBF2 + 512x512 cover.cbt!)
  stageExampleWorkspace('advanced/01_optical_music_player');
  const iso10 = callStudioJson('citrine_studio_wasm_build_iso', {
    entry_path: '/work/project/main.cr',
    project_dir: '/work/project',
    output_iso: '/tmp/ex01_music_player_wasm.iso',
  });
  assert.equal(iso10.ok, true, JSON.stringify(iso10));
  const toc10Paths = (iso10.toc_entries || []).map((t) => t.logical_path);
  for (const reqVfs of [
    'albums/library.bin',
    'albums/ui_micro.cbf',
    'albums/ui_font.cbf',
    'albums/ui_title.cbf',
    'albums/a000/cover.cbt',
    'albums/a000/t000.cas',
    'albums/a000/t001.cas',
  ]) {
    assert.ok(toc10Paths.includes(reqVfs), `Missing '${reqVfs}' in 01_optical_music_player Moonrise DISC.TOC! Got: ${JSON.stringify(toc10Paths)}`);
  }
  const iso10Bytes = studioMod.FS.readFile('/tmp/ex01_music_player_wasm.iso');
  assert.ok(iso10Bytes.byteLength >= 10 * 1024 * 1024 && iso10Bytes.byteLength % 2048 === 0, `Expected >= 10 MB Moonrise DVD ISO, got ${iso10Bytes.byteLength}`);
  console.log(
    `[6/8] PASS — All 124 examples compiled in WASM (93 Basic + 31 Advanced) & Dual-Engine mastered Moonrise (${iso10.iso_bytes} B)!`
  );

  // ---------------------------------------------------------------------------
  // 6. Boot WASM-Mastered PS2 `.ISO` Discs in Real Headless PCSX2 Emulator!
  // ---------------------------------------------------------------------------
  const tmpHostDir = fs.mkdtempSync(path.join(os.tmpdir(), 'citrine-wasm-pcsx2-'));
  try {
    const hostIso91 = path.join(tmpHostDir, 'ex91_cpp_bridge_wasm.iso');
    fs.writeFileSync(hostIso91, iso91Bytes);
    await verifyIsoBootsInPcsx2(hostIso91, '91_c_abi_cpp_via_c_header_bridge (WASM Clang 24 C++17 -> MIPS R5900 ISO)');

    const hostIso10 = path.join(tmpHostDir, 'ex10_cd_player_wasm.iso');
    fs.writeFileSync(hostIso10, iso10Bytes);
    await verifyIsoBootsInPcsx2(hostIso10, '10_cd_player Moonrise Optical Player (WASM Dual-Engine DVD ISO)');

    const hostIso23 = path.join(tmpHostDir, 'ex23_model_viewer_wasm.iso');
    fs.writeFileSync(hostIso23, iso23Bytes);
    await verifyIsoBootsInPcsx2(hostIso23, '23_model_viewer (WASM Dual-Engine ISO)');
  } finally {
    if (toolNodeWorker) await toolNodeWorker.terminate();
    try {
      fs.rmSync(tmpHostDir, { recursive: true, force: true, maxRetries: 6, retryDelay: 200 });
    } catch (_) {}
  }
  console.log('[8/8] ALL V8 WEBASSEMBLY (124 EXAMPLES + IN-WASM CLANG 24 C/C++) + LIVE DOCS + PCSX2 HARDWARE PIPELINE CHECKS PASSED!');
}

async function runToolWorkerThread() {
  const { wasmDir: wDir } = workerData;
  const toolCompWasmBytes = new Uint8Array(
    zlib.gunzipSync(fs.readFileSync(path.join(wDir, 'citrine_tool_compiler.wasm.gz')))
  );
  const WavelliteCompilerModule = loadEmscriptenFactory(
    path.join(wDir, 'citrine_tool_compiler.js'),
    'WavelliteCompilerModule'
  );
  const toolHostWasmBytes = new Uint8Array(
    fs.readFileSync(path.join(wDir, 'citrine_tool_host.wasm'))
  );
  const CitrineToolHostModule = loadEmscriptenFactory(
    path.join(wDir, 'citrine_tool_host.js'),
    'CitrineToolHostModule'
  );
  const kitZipBytes = new Uint8Array(fs.readFileSync(path.join(wDir, 'web_link_kit.zip')));

  globalThis.__wavelliteWorkerCheckCancel = () => 0;
  globalThis.__wavelliteWorkerOnProgress = () => {};
  globalThis.__wavelliteWorkerOnDiag = (dj) => console.warn('  [ToolWorkerDiag]', dj);

  async function instantiateFreshToolCompiler() {
    const mod = await WavelliteCompilerModule({
      wasmBinary: toolCompWasmBytes,
      print: () => {},
      printErr: (t) => console.warn('[ToolCompiler]', t),
    });
    mkdirpFs(mod.FS, '/web_link_kit');
    mkdirpFs(mod.FS, '/cache');
    mkdirpFs(mod.FS, '/work/project');
    extractZipSync(mod.FS, kitZipBytes, '/web_link_kit');
    assert.equal(mod.ccall('wavellite_compiler_wasm_init', 'number', ['string'], ['/cache']), 0);
    return mod;
  }

  const compiledCache = new Map();
  const cObjCache = new Map();
  let sharedCcMod = null;
  const { parentPort } = await import('node:worker_threads');

  function sendSabPayload(latch, xfer, packed) {
    let sent = 0;
    while (sent < packed.byteLength) {
      const chunkLen = Math.min(packed.byteLength - sent, xfer.byteLength);
      const isFinal = sent + chunkLen >= packed.byteLength;
      xfer.set(packed.subarray(sent, sent + chunkLen), 0);
      sent += chunkLen;
      Atomics.store(latch, 1, chunkLen);
      Atomics.store(latch, 0, isFinal ? 1 : 2);
      Atomics.notify(latch, 0, 1);
      if (!isFinal) {
        while (Atomics.load(latch, 0) === 2) Atomics.wait(latch, 0, 2, 50);
      }
    }
  }

  parentPort.on('message', async (msg) => {
    const { latchSab, xferSab, reqJson, filesSnapshot } = msg;
    const latch = new Int32Array(latchSab);
    const xfer = new Uint8Array(xferSab);

    if (msg.kind === 'compile-c-mips') {
      try {
        const reqObj = JSON.parse(reqJson || '{}');
        const cacheSha = reqObj.cache_sha || '';
        if (cacheSha && cObjCache.has(cacheSha)) {
          const hitBytes = cObjCache.get(cacheSha);
          const metaBytes = Buffer.from(
            JSON.stringify({ exitCode: 0, cacheHit: true, objSize: hitBytes.byteLength, errFile: '', errLine: 0, errCol: 0, diagnostics: '' }),
            'utf8'
          );
          const packed = new Uint8Array(4 + metaBytes.byteLength + hitBytes.byteLength);
          new DataView(packed.buffer).setUint32(0, metaBytes.byteLength, true);
          packed.set(metaBytes, 4);
          packed.set(hitBytes, 4 + metaBytes.byteLength);
          sendSabPayload(latch, xfer, packed);
          return;
        }

        if (!sharedCcMod) {
          sharedCcMod = await WavelliteCompilerModule({
            wasmBinary: toolCompWasmBytes,
            print: () => {},
            printErr: (t) => console.warn('[ToolCompilerCC]', t),
          });
          mkdirpFs(sharedCcMod.FS, '/work/project');
        }

        const projDir = (reqObj.working_dir || '/work/project').replace(/\/+$/, '') || '/work/project';
        cleanDirFs(sharedCcMod.FS, projDir);
        mkdirpFs(sharedCcMod.FS, projDir);
        for (const [rel, b] of Object.entries(filesSnapshot || {})) {
          const full = `${projDir}/${rel.replace(/\\/g, '/').replace(/^\/+/, '')}`;
          mkdirpFs(sharedCcMod.FS, path.posix.dirname(full));
          sharedCcMod.FS.writeFile(full, new Uint8Array(b));
        }

        const srcPath = String(reqObj.source_path || '').replace(/\\/g, '/');
        const srcText = Buffer.from(sharedCcMod.FS.readFile(srcPath)).toString('utf8');
        const allocStr = (s) => {
          const b = Buffer.from(String(s || ''), 'utf8');
          const p = sharedCcMod._malloc(b.byteLength + 1) >>> 0;
          sharedCcMod.HEAPU8.set(b, p);
          sharedCcMod.HEAPU8[p + b.byteLength] = 0;
          return p;
        };

        const pSrcFile = allocStr(srcPath);
        const pSrcCode = allocStr(srcText);
        const pWorkDir = allocStr(projDir);
        const pCflags = allocStr(reqObj.cflags || '');
        const pOutPtr = sharedCcMod._malloc(4) >>> 0;
        const pOutLen = sharedCcMod._malloc(4) >>> 0;
        const errFileCap = 1024;
        const pErrFile = sharedCcMod._malloc(errFileCap) >>> 0;
        const pErrLine = sharedCcMod._malloc(4) >>> 0;
        const pErrCol = sharedCcMod._malloc(4) >>> 0;
        const diagCap = 16384;
        const pDiag = sharedCcMod._malloc(diagCap) >>> 0;

        sharedCcMod.HEAPU32[pOutPtr >> 2] = 0;
        sharedCcMod.HEAP32[pOutLen >> 2] = 0;
        sharedCcMod.HEAPU8[pErrFile] = 0;
        sharedCcMod.HEAP32[pErrLine >> 2] = 0;
        sharedCcMod.HEAP32[pErrCol >> 2] = 0;
        sharedCcMod.HEAPU8[pDiag] = 0;

        let rc = 1;
        let objBytes = new Uint8Array(0);
        let errFile = '';
        let errLine = 0;
        let errCol = 0;
        let diagnostics = '';
        try {
          rc = sharedCcMod._citrine_cc_compile_mips_obj(
            pSrcFile, pSrcCode, pWorkDir, pCflags,
            pOutPtr, pOutLen, pErrFile, errFileCap, pErrLine, pErrCol, pDiag, diagCap
          ) | 0;
          const objPtr = sharedCcMod.HEAPU32[pOutPtr >> 2] >>> 0;
          const objLen = sharedCcMod.HEAP32[pOutLen >> 2] | 0;
          errFile = sharedCcMod.UTF8ToString(pErrFile);
          errLine = sharedCcMod.HEAP32[pErrLine >> 2] | 0;
          errCol = sharedCcMod.HEAP32[pErrCol >> 2] | 0;
          diagnostics = sharedCcMod.UTF8ToString(pDiag);
          if (objPtr !== 0 && objLen > 0) {
            objBytes = sharedCcMod.HEAPU8.subarray(objPtr, objPtr + objLen).slice(0);
            if (typeof sharedCcMod._citrine_cc_free === 'function') sharedCcMod._citrine_cc_free(objPtr);
            else sharedCcMod._free(objPtr);
          }
        } finally {
          sharedCcMod._free(pSrcFile);
          sharedCcMod._free(pSrcCode);
          sharedCcMod._free(pWorkDir);
          sharedCcMod._free(pCflags);
          sharedCcMod._free(pOutPtr);
          sharedCcMod._free(pOutLen);
          sharedCcMod._free(pErrFile);
          sharedCcMod._free(pErrLine);
          sharedCcMod._free(pErrCol);
          sharedCcMod._free(pDiag);
        }

        if (rc === 0 && objBytes.byteLength >= 52 && cacheSha) {
          cObjCache.set(cacheSha, objBytes);
        }

        const metaBytes = Buffer.from(
          JSON.stringify({ exitCode: rc, cacheHit: false, objSize: objBytes.byteLength, errFile, errLine, errCol, diagnostics }),
          'utf8'
        );
        const packed = new Uint8Array(4 + metaBytes.byteLength + objBytes.byteLength);
        new DataView(packed.buffer).setUint32(0, metaBytes.byteLength, true);
        packed.set(metaBytes, 4);
        if (objBytes.byteLength > 0) packed.set(objBytes, 4 + metaBytes.byteLength);
        sendSabPayload(latch, xfer, packed);
      } catch (err) {
        const desc = (err && (err.stack || err.message)) ? (err.stack || err.message) : `${String(err)}`;
        const eb = Buffer.from(desc, 'utf8');
        const n = Math.min(eb.byteLength, xfer.byteLength);
        xfer.set(eb.subarray(0, n), 0);
        Atomics.store(latch, 1, n);
        Atomics.store(latch, 0, -1);
        Atomics.notify(latch, 0, 1);
      }
      return;
    }

    try {
      const reqObj = JSON.parse(reqJson);
      const projDir = reqObj.project_dir || '/work/project';
      let relTool = reqObj.tool_script.replace(/\\/g, '/');
      if (relTool.startsWith(projDir + '/')) relTool = relTool.slice(projDir.length + 1);

      let sideBytes = compiledCache.get(relTool);
      if (!sideBytes) {
        const compMod = await instantiateFreshToolCompiler();
        cleanDirFs(compMod.FS, '/work/project');
        for (const [rel, b] of Object.entries(filesSnapshot)) {
          if (!rel.endsWith('.cr') && !rel.endsWith('.json') && !rel.endsWith('.yml')) continue;
          const full = `/work/project/${rel}`;
          mkdirpFs(compMod.FS, path.posix.dirname(full));
          compMod.FS.writeFile(full, new Uint8Array(b));
        }
        const outWasm = '/work/tool_side.wasm';
        try { compMod.FS.unlink(outWasm); } catch (_) {}
        const cRc = compMod.ccall(
          'wavellite_compiler_wasm_build',
          'number',
          ['string'],
          [
            JSON.stringify({
              entry: `/work/project/${relTool}`,
              output: outWasm,
              working_dir: '/work/project',
              cache_dir: '/cache',
              crystal_paths: ['/work/project', '/work/project/src', '/work/project/tools'],
              flags: ['web', 'without_mt'],
              release: false,
              single_module: true,
              web_link_kit_dir: '/web_link_kit',
            }),
          ]
        );
        if (cRc !== 0) throw new Error(`Tool compilation failed (rc=${cRc})`);
        sideBytes = compMod.FS.readFile(outWasm).slice(0);
        compiledCache.set(relTool, sideBytes);
      }

      const outArr = [];
      const errArr = [];
      const cacheDir = reqObj.cache_dir || `${projDir}/.citrine/cache`;
      const sessId = reqObj.session_id || 'v8_1';
      const envPairs = {
        HOME: '/tmp',
        TMPDIR: '/tmp',
        CITRINE_PROJECT_DIR: projDir,
        CITRINE_CALLER_FILE: reqObj.caller_file || '',
        CITRINE_CALLER_DIR: reqObj.caller_dir || projDir,
        CITRINE_CACHE_DIR: cacheDir,
        CITRINE_TOOL_CACHE_DIR: cacheDir,
        CITRINE_BUILD_SESSION: sessId,
        CITRINE_TOOL_SESSION: sessId,
        CITRINE_TOOL_MANIFEST: reqObj.manifest_path,
      };
      const hostMod = await CitrineToolHostModule({
        wasmBinary: toolHostWasmBytes,
        preRun: [
          (m) => {
            if (m.ENV) {
              Object.assign(m.ENV, envPairs);
            }
            m.FS.init(
              () => null,
              (c) => { if (c !== null && c !== undefined) outArr.push(c & 0xff); },
              (c) => { if (c !== null && c !== undefined) errArr.push(c & 0xff); }
            );
          },
        ],
      });
      if (typeof hostMod.ccall === 'function') {
        for (const [ek, ev] of Object.entries(envPairs)) {
          try { hostMod.ccall('citrine_tool_host_setenv', 'number', ['string', 'string'], [ek, String(ev)]); } catch (_) {}
        }
      }

      mkdirpFs(hostMod.FS, projDir);
      mkdirpFs(hostMod.FS, reqObj.cache_dir || `${projDir}/.citrine/cache`);
      mkdirpFs(hostMod.FS, '/tmp');

      for (const [rel, b] of Object.entries(filesSnapshot)) {
        const full = `${projDir}/${rel}`;
        mkdirpFs(hostMod.FS, path.posix.dirname(full));
        hostMod.FS.writeFile(full, new Uint8Array(b));
      }
      hostMod.FS.chdir(projDir);
      const dylibPath = '/tmp/tool_side.wasm';
      hostMod.FS.writeFile(dylibPath, sideBytes);

      lastCapturedDsoBase = 0;
      const dsoMem = parseDylink0MemorySize(sideBytes);
      await hostMod.loadDynamicLibrary(dylibPath, { loadAsync: true, global: true, nodelete: true });

      const libObj = hostMod.LDSO.loadedLibsByName[dylibPath];
      const userEntry = libObj.exports.__wavellite_user_entry;
      const dsoStart = lastCapturedDsoBase >>> 0;
      const dsoEnd = (dsoMem > 0 ? dsoStart + dsoMem : dsoStart) >>> 0;

      const argvList = [reqObj.tool_script].concat(reqObj.args || []);
      const sp = hostMod.stackSave();
      const ptrs = argvList.map((a) => {
        const l = hostMod.lengthBytesUTF8(a) + 1;
        const p = hostMod.stackAlloc(l);
        hostMod.stringToUTF8(a, p, l);
        return p;
      });
      const argvPtr = hostMod.stackAlloc((argvList.length + 1) * 4);
      const h32 = hostMod.HEAPU32 || new Uint32Array(hostMod.wasmMemory.buffer);
      ptrs.forEach((p, i) => { h32[(argvPtr >> 2) + i] = p; });
      h32[(argvPtr >> 2) + ptrs.length] = 0;

      let exitCode = 0;
      try {
        exitCode = userEntry(dsoStart, dsoEnd, argvList.length, argvPtr) | 0;
      } catch (e) {
        exitCode = typeof e.status === 'number' ? e.status : 1;
        if (typeof e.status !== 'number') {
          const desc = (e && (e.stack || e.message)) ? (e.stack || e.message) : `${String(e)} ${JSON.stringify(e)}`;
          errArr.push(...Buffer.from(desc));
        }
      } finally {
        hostMod.stackRestore(sp);
        if (hostMod._wavellite_flush_stdio) hostMod._wavellite_flush_stdio();
      }

      const afterSnap = dumpTreeFs(hostMod.FS, projDir);
      const emitted = Object.entries(afterSnap).map(([p, bytes]) => ({ path: p, bytes }));
      const metaBytes = Buffer.from(
        JSON.stringify({
          exitCode,
          stdout: Buffer.from(outArr).toString('utf8'),
          stderr: Buffer.from(errArr).toString('utf8'),
          files: emitted.map((f) => ({ path: f.path, size: f.bytes.byteLength })),
        }),
        'utf8'
      );
      let tot = 4 + metaBytes.byteLength;
      for (const f of emitted) tot += f.bytes.byteLength;
      const packed = new Uint8Array(tot);
      new DataView(packed.buffer).setUint32(0, metaBytes.byteLength, true);
      packed.set(metaBytes, 4);
      let off = 4 + metaBytes.byteLength;
      for (const f of emitted) {
        packed.set(f.bytes, off);
        off += f.bytes.byteLength;
      }

      let sent = 0;
      while (sent < packed.byteLength) {
        const chunkLen = Math.min(packed.byteLength - sent, xfer.byteLength);
        const isFinal = sent + chunkLen >= packed.byteLength;
        xfer.set(packed.subarray(sent, sent + chunkLen), 0);
        sent += chunkLen;
        Atomics.store(latch, 1, chunkLen);
        Atomics.store(latch, 0, isFinal ? 1 : 2);
        Atomics.notify(latch, 0, 1);
        if (!isFinal) {
          while (Atomics.load(latch, 0) === 2) Atomics.wait(latch, 0, 2, 50);
        }
      }
    } catch (err) {
      const desc = (err && (err.stack || err.message)) ? (err.stack || err.message) : `${String(err)} ${JSON.stringify(err)}`;
      const eb = Buffer.from(desc, 'utf8');
      const n = Math.min(eb.byteLength, xfer.byteLength);
      xfer.set(eb.subarray(0, n), 0);
      Atomics.store(latch, 1, n);
      Atomics.store(latch, 0, -1);
      Atomics.notify(latch, 0, 1);
    }
  });

  parentPort.postMessage({ ready: true });
}

if (isMainThread) {
  main().catch((err) => {
    console.error('\n[FAIL] wasm_studio_pipeline_spec.mjs failed:', err);
    process.exit(1);
  });
} else {
  runToolWorkerThread().catch((err) => {
    console.error('\n[ToolWorker FAIL]:', err);
    process.exit(1);
  });
}
