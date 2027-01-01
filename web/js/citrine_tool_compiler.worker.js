// =============================================================================
// Citrine Web Studio — Engine 2: Lazy Macro-Tool Compiler & Runner Worker
// =============================================================================
// Lazily invoked ONLY when a Citrine project calls `{{ run("tools/*.cr") }}`
// (such as Examples 10, 22, 23, 24 or custom user asset pipeline scripts).
//
// Pipeline:
//   1. Computes SHA-256 fingerprint over all `tools/**/*.cr` sources in workspace
//      + `manifest.toolCompilerSha256`, checking IndexedDB (`citrine_studio_v1`
//      `tool_cache`) first so repeat builds execute in < 50 ms!
//   2. On cache miss, lazy-loads `wasm/citrine_tool_compiler.wasm.gz` (LLVM 24 +
//      `sol-vin/crystal` + `lldWasm` + packed `std` + `citrine/tools` VFS) and
//      compiles `tools/*.cr` to a `SIDE_MODULE=2` `.wasm` binary.
//   3. Instantiates a disposable `CitrineToolHostModule` (`MAIN_MODULE=1` with
//      statically embedded FFmpeg 7.1.1 `citrine_media_*` exports), populates
//      `/work/project`, runs the tool with `CITRINE_PROJECT_DIR` &
//      `CITRINE_TOOL_MANIFEST`, collects all newly created/modified files, and
//      streams the binary response back to `citrine_studio.worker.js` over an
//      8 MB `SharedArrayBuffer` ring pipe + `Atomics.notify`!
// =============================================================================

import {
  fetchBytesWithProgress,
  gunzipIfNeeded,
  isValidWasmBinary,
  loadWasmManifest,
  loadCachedArtifact,
  evaluateEmscriptenModuleFactory,
} from './wasm_loader.js';
import {
  getCachedMacroToolWasm,
  putCachedMacroToolWasm,
  getCachedMipsObj,
  putCachedMipsObj,
} from './storage.js';

const MAX_COMPILER_REUSE_BYTES = 900 * 1024 * 1024;
const buildLogChannel =
  typeof BroadcastChannel !== 'undefined' ? new BroadcastChannel('citrine_build_logs_v1') : null;

let lastBroadcastStageText = '';
function broadcastToolLog(level, text, stage = '') {
  const clean = String(text || '').replace(/\r/g, '').trimEnd();
  if (!clean && !stage) return;
  if (level === 'stage' && clean && clean === lastBroadcastStageText) return;
  if (clean) lastBroadcastStageText = clean;
  if (buildLogChannel) {
    try {
      buildLogChannel.postMessage({
        type: 'build-log',
        source: 'macro-tool',
        level,
        text: clean,
        stage,
        ts: Date.now(),
      });
    } catch (_) {}
  }
}

let compilerInitPromise = null;
let compilerModule = null;
let cachedCompilerWasm = null;
let cachedKitBytes = null;
let cachedManifest = null;
let cachedBaseUrl = '';
let activeCompilerMemory = null;

let hostFactoryLoaded = false;
let cachedHostWasm = null;
let lastCapturedDsoBase = 0;

// Intercept WebAssembly.instantiate to track compiler heap & SIDE_MODULE `__memory_base`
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
      try {
        const mb = imports.env.__memory_base;
        if (typeof mb === 'number') lastCapturedDsoBase = mb >>> 0;
        else if (mb && typeof mb === 'object' && 'value' in mb) lastCapturedDsoBase = Number(mb.value) >>> 0;
      } catch (_) {}
    }
  }
  const res = await origInstantiate(source, imports);
  const inst = res && res.instance ? res.instance : res;
  if (inst && inst.exports && inst.exports.memory instanceof WebAssembly.Memory) {
    if (inst.exports._wavellite_compiler_wasm_build || inst.exports.wavellite_compiler_wasm_build) {
      activeCompilerMemory = inst.exports.memory;
    }
  }
  return res;
};

function mkdirpSync(FS, dirPath) {
  const parts = String(dirPath).split('/').filter(Boolean);
  let cur = '';
  for (const p of parts) {
    cur += '/' + p;
    try { FS.mkdir(cur); } catch (_) {}
  }
}

function cleanDirSync(FS, dirPath) {
  let entries = [];
  try { entries = FS.readdir(dirPath); } catch (_) { return; }
  for (const name of entries) {
    if (name === '.' || name === '..') continue;
    const full = dirPath.replace(/\/+$/, '') + '/' + name;
    try {
      const st = FS.stat(full);
      if (FS.isDir(st.mode)) {
        cleanDirSync(FS, full);
        FS.rmdir(full);
      } else {
        FS.unlink(full);
      }
    } catch (_) {}
  }
}

async function extractZipToFs(FS, zipBytes, destRoot) {
  const view = new DataView(zipBytes.buffer, zipBytes.byteOffset, zipBytes.byteLength);
  let eocd = -1;
  for (let i = zipBytes.byteLength - 22; i >= Math.max(0, zipBytes.byteLength - 65558); i--) {
    if (view.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error('Invalid web_link_kit.zip');
  const count = view.getUint16(eocd + 10, true);
  let cdPos = view.getUint32(eocd + 16, true);
  const dec = new TextDecoder('utf-8');
  mkdirpSync(FS, destRoot);

  for (let idx = 0; idx < count; idx++) {
    if (view.getUint32(cdPos, true) !== 0x02014b50) break;
    const method = view.getUint16(cdPos + 10, true);
    const compSize = view.getUint32(cdPos + 20, true);
    const nameLen = view.getUint16(cdPos + 28, true);
    const extraLen = view.getUint16(cdPos + 30, true);
    const commentLen = view.getUint16(cdPos + 32, true);
    const lfhOff = view.getUint32(cdPos + 42, true);
    const name = dec.decode(zipBytes.subarray(cdPos + 46, cdPos + 46 + nameLen)).replace(/\\/g, '/');
    cdPos += 46 + nameLen + extraLen + commentLen;
    if (!name || name.endsWith('/') || name.includes('..')) continue;

    const lfhNameLen = view.getUint16(lfhOff + 26, true);
    const lfhExtraLen = view.getUint16(lfhOff + 28, true);
    const start = lfhOff + 30 + lfhNameLen + lfhExtraLen;
    const comp = zipBytes.subarray(start, start + compSize);
    let data = comp;
    if (method === 8) {
      const ds = new DecompressionStream('deflate-raw');
      const w = ds.writable.getWriter();
      w.write(comp).then(() => w.close()).catch(() => {});
      data = new Uint8Array(await new Response(ds.readable).arrayBuffer());
    }
    const dst = destRoot.replace(/\/+$/, '') + '/' + name.replace(/^\/+/, '');
    const slash = dst.lastIndexOf('/');
    if (slash > 0) mkdirpSync(FS, dst.slice(0, slash));
    FS.writeFile(dst, data);
  }
}

function readULEB128(bytes, st) {
  let res = 0;
  let shift = 0;
  while (st.pos < bytes.length) {
    const b = bytes[st.pos++];
    res |= (b & 0x7f) << shift;
    if ((b & 0x80) === 0) break;
    shift += 7;
  }
  return res >>> 0;
}

function parseDylink0MemorySize(wasmBytes) {
  if (!wasmBytes || wasmBytes.length < 16) return 0;
  const st = { pos: 8 };
  const dec = new TextDecoder('utf-8');
  while (st.pos < wasmBytes.length) {
    const secId = wasmBytes[st.pos++];
    const secSize = readULEB128(wasmBytes, st);
    const secEnd = st.pos + secSize;
    if (secId === 0) {
      const nLen = readULEB128(wasmBytes, st);
      const name = dec.decode(wasmBytes.subarray(st.pos, st.pos + nLen));
      st.pos += nLen;
      if (name === 'dylink.0') {
        while (st.pos < secEnd) {
          const subType = wasmBytes[st.pos++];
          const subSize = readULEB128(wasmBytes, st);
          const subEnd = st.pos + subSize;
          if (subType === 1) return readULEB128(wasmBytes, st);
          st.pos = subEnd;
        }
      }
    }
    st.pos = secEnd;
  }
  return 0;
}

async function computeToolCacheSha(baseUrl, relToolScript, filesSnapshot) {
  if (!cachedManifest) {
    cachedManifest = await loadWasmManifest(baseUrl);
  }
  const parts = [`compiler:${cachedManifest.toolCompilerSha256 || 'dev'}`, `entry:${relToolScript}`];
  const keys = Object.keys(filesSnapshot).filter((k) => k.endsWith('.cr')).sort();
  const dec = new TextDecoder('utf-8');
  for (const k of keys) {
    const val = filesSnapshot[k];
    const str = typeof val === 'string' ? val : dec.decode(val);
    parts.push(`---${k}---\n${str}`);
  }
  const joined = new TextEncoder().encode(parts.join('\n'));
  const digest = await crypto.subtle.digest('SHA-256', joined);
  return Array.from(new Uint8Array(digest))
    .map((b) => b.toString(16).padStart(2, '0'))
    .join('')
    .slice(0, 32);
}

async function ensureToolCompilerLoaded(baseUrl) {
  if (compilerInitPromise) return compilerInitPromise;
  compilerInitPromise = (async () => {
    cachedBaseUrl = baseUrl;
    if (!cachedManifest) cachedManifest = await loadWasmManifest(baseUrl);

    self.__wavelliteWorkerCheckCancel = () => 0;
    self.__wavelliteWorkerOnProgress = (idx, total, stageName) => {
      const cleanStage = String(stageName || '').split('|')[0];
      const txt = `Compiling macro tool (${idx}/${total}: ${cleanStage})…`;
      self.postMessage({ type: 'tool-status', text: txt });
      broadcastToolLog('stage', txt, txt);
    };
    self.__wavelliteWorkerOnDiag = (diagJson) => {
      self.postMessage({ type: 'tool-diag', diagJson });
    };

    const tag = cachedManifest.toolCompilerSha256 || 'dev';
    const kitTag = cachedManifest.kitSha256 || tag;

    const [wasmRes, kitRes, jsRes] = await Promise.all([
      loadCachedArtifact(
        baseUrl,
        'tool-compiler-wasm',
        tag,
        async () => {
          const gzUrl = new URL('wasm/citrine_tool_compiler.wasm.gz', baseUrl).href;
          const gz = await fetchBytesWithProgress(gzUrl, cachedManifest.toolCompilerGzBytes, (loaded, tot) => {
            const mb = (loaded / (1024 * 1024)).toFixed(1);
            const totStr = tot > 0 ? ` / ${(tot / (1024 * 1024)).toFixed(1)} MB` : ' MB';
            const txt = `Loading macro-tool compiler (${mb}${totStr})…`;
            self.postMessage({ type: 'tool-status', text: txt });
            broadcastToolLog('stage', '', txt);
          });
          self.postMessage({ type: 'tool-status', text: 'Decompressing LLVM 24 macro-tool compiler…' });
          broadcastToolLog('stage', 'Decompressing LLVM 24 macro-tool compiler…', 'Decompressing LLVM 24…');
          return await gunzipIfNeeded(gz);
        },
        isValidWasmBinary
      ),
      loadCachedArtifact(
        baseUrl,
        'web-link-kit',
        kitTag,
        async () => fetchBytesWithProgress(new URL('wasm/web_link_kit.zip', baseUrl).href, 0),
        (b) => b && b.byteLength > 22 && b[0] === 0x50 && b[1] === 0x4b
      ),
      loadCachedArtifact(
        baseUrl,
        'tool-compiler-js',
        tag,
        async () => fetchBytesWithProgress(new URL('wasm/citrine_tool_compiler.js', baseUrl).href, 0),
        (b) => b && b.byteLength > 512
      ),
    ]);

    cachedCompilerWasm = wasmRes.bytes;
    cachedKitBytes = kitRes.bytes;
    const jsText = new TextDecoder('utf-8').decode(jsRes.bytes);
    evaluateEmscriptenModuleFactory(
      jsText,
      'WavelliteCompilerModule',
      new URL('wasm/citrine_tool_compiler.js', baseUrl).href
    );

    compilerModule = await instantiateFreshCompiler();
    return compilerModule;
  })();
  return compilerInitPromise;
}

async function instantiateFreshCompiler() {
  activeCompilerMemory = null;
  const mod = await self.WavelliteCompilerModule({
    wasmBinary: cachedCompilerWasm,
    locateFile: (p) => new URL('wasm/' + p, cachedBaseUrl).href,
    print: () => {},
    printErr: (t) => console.warn('[CitrineToolCompiler]', t),
  });
  mkdirpSync(mod.FS, '/web_link_kit');
  mkdirpSync(mod.FS, '/cache');
  mkdirpSync(mod.FS, '/work/project');
  await extractZipToFs(mod.FS, cachedKitBytes, '/web_link_kit');
  const rc = mod.ccall('wavellite_compiler_wasm_init', 'number', ['string'], ['/cache']);
  if (rc !== 0) {
    throw new Error(`Macro-tool compiler VFS init failed (rc=${rc})`);
  }
  return mod;
}

async function getHealthyCompiler(baseUrl) {
  await ensureToolCompilerLoaded(baseUrl);
  const usedBytes =
    activeCompilerMemory && activeCompilerMemory.buffer ? activeCompilerMemory.buffer.byteLength : 0;
  if (!compilerModule || usedBytes > MAX_COMPILER_REUSE_BYTES) {
    compilerModule = await instantiateFreshCompiler();
  }
  return compilerModule;
}

async function ensureToolHostLoaded(baseUrl) {
  if (!cachedManifest) cachedManifest = await loadWasmManifest(baseUrl);
  const hostTag = cachedManifest.toolHostSha256 || 'dev';

  if (!hostFactoryLoaded) {
    const jsRes = await loadCachedArtifact(
      baseUrl,
      'tool-host-js',
      hostTag,
      async () => fetchBytesWithProgress(new URL('wasm/citrine_tool_host.js', baseUrl).href, 0),
      (b) => b && b.byteLength > 512
    );
    evaluateEmscriptenModuleFactory(
      new TextDecoder('utf-8').decode(jsRes.bytes),
      'CitrineToolHostModule',
      new URL('wasm/citrine_tool_host.js', baseUrl).href
    );
    hostFactoryLoaded = true;
  }

  if (!cachedHostWasm) {
    const wasmRes = await loadCachedArtifact(
      baseUrl,
      'tool-host-wasm',
      hostTag,
      async () =>
        fetchBytesWithProgress(
          new URL('wasm/citrine_tool_host.wasm', baseUrl).href,
          cachedManifest.toolHostBytes
        ),
      isValidWasmBinary
    );
    cachedHostWasm = wasmRes.bytes;
  }
}

async function compileMacroToolSideModule(baseUrl, relToolScript, filesSnapshot) {
  const sha = await computeToolCacheSha(baseUrl, relToolScript, filesSnapshot);
  const cached = await getCachedMacroToolWasm(sha);
  if (cached && isValidWasmBinary(cached)) {
    const txt = `Using cached compiled tool (${relToolScript})`;
    self.postMessage({ type: 'tool-status', text: `${txt}…` });
    broadcastToolLog('info', txt, txt);
    return cached;
  }
  broadcastToolLog('stage', `Compiling ${relToolScript} to WebAssembly SIDE_MODULE…`, `Compiling ${relToolScript}`);

  let lastDiagMsg = '';
  const prevDiag = self.__wavelliteWorkerOnDiag;
  const mod = await getHealthyCompiler(baseUrl);
  self.__wavelliteWorkerOnDiag = (dj) => {
    try {
      const d = JSON.parse(dj);
      if (d && d.formatted) lastDiagMsg += d.formatted + '\n';
      else if (d && d.message) lastDiagMsg += d.message + '\n';
    } catch (_) {}
    if (prevDiag) prevDiag(dj);
  };

  try {
    const FS = mod.FS;
    const projDir = '/work/project';
    mkdirpSync(FS, projDir);
    cleanDirSync(FS, projDir);

    const enc = new TextEncoder();
    for (const rel of Object.keys(filesSnapshot)) {
      if (!rel.endsWith('.cr') && !rel.endsWith('.yml') && !rel.endsWith('.json')) continue;
      const full = `${projDir}/${rel.replace(/^\/+/, '')}`;
      const slash = full.lastIndexOf('/');
      if (slash > 0) mkdirpSync(FS, full.slice(0, slash));
      const v = filesSnapshot[rel];
      FS.writeFile(full, typeof v === 'string' ? enc.encode(v) : new Uint8Array(v));
    }

    const outWasm = '/work/macro_tool.wasm';
    try { FS.unlink(outWasm); } catch (_) {}

    const req = {
      entry: `${projDir}/${relToolScript.replace(/^\/+/, '')}`,
      output: outWasm,
      working_dir: projDir,
      cache_dir: '/cache',
      crystal_paths: [projDir, `${projDir}/src`, `${projDir}/tools`],
      flags: ['web', 'without_mt'],
      release: false,
      single_module: true,
      web_link_kit_dir: '/web_link_kit',
    };

    const rc = mod.ccall('wavellite_compiler_wasm_build', 'number', ['string'], [JSON.stringify(req)]);
    if (rc !== 0) {
      throw new Error(`Failed compiling macro tool '${relToolScript}' (exit ${rc}):\n${lastDiagMsg}`);
    }

    const wasmBytes = FS.readFile(outWasm).slice(0);
    await putCachedMacroToolWasm(sha, wasmBytes);
    return wasmBytes;
  } finally {
    self.__wavelliteWorkerOnDiag = prevDiag;
  }
}

function snapshotFsTree(FS, rootDir) {
  const map = new Map();
  function walk(cur, relPrefix) {
    let entries = [];
    try { entries = FS.readdir(cur); } catch (_) { return; }
    for (const name of entries) {
      if (name === '.' || name === '..') continue;
      const full = `${cur}/${name}`;
      const rel = relPrefix ? `${relPrefix}/${name}` : name;
      try {
        const st = FS.stat(full);
        if (FS.isDir(st.mode)) {
          walk(full, rel);
        } else {
          map.set(rel, { size: st.size, mtime: st.mtime ? new Date(st.mtime).getTime() : 0, full });
        }
      } catch (_) {}
    }
  }
  walk(rootDir, '');
  return map;
}

async function runMacroToolInHost(baseUrl, sideWasmBytes, reqObj, filesSnapshot) {
  await ensureToolHostLoaded(baseUrl);
  const shortScript = String(reqObj.tool_script || 'tool.cr').replace(/^\/work\/project\//, '');
  const runMsg = `Running asset packer (${shortScript})…`;
  self.postMessage({ type: 'tool-status', text: runMsg });
  broadcastToolLog('stage', runMsg, runMsg);

  const outChunks = [];
  const errChunks = [];
  const liveErrLine = [];
  const projDir = reqObj.project_dir || '/work/project';
  const manifestPath = reqObj.manifest_path || `${projDir}/.citrine/cache/tool_manifest.json`;
  const cacheDir = reqObj.cache_dir || `${projDir}/.citrine/cache`;
  const sessionId = reqObj.session_id || 'web_1';
  const envPairs = {
    HOME: '/tmp',
    TMPDIR: '/tmp',
    CITRINE_PROJECT_DIR: projDir,
    CITRINE_CALLER_FILE: reqObj.caller_file || '',
    CITRINE_CALLER_DIR: reqObj.caller_dir || projDir,
    CITRINE_CACHE_DIR: cacheDir,
    CITRINE_TOOL_CACHE_DIR: cacheDir,
    CITRINE_BUILD_SESSION: sessionId,
    CITRINE_TOOL_SESSION: sessionId,
    CITRINE_TOOL_MANIFEST: manifestPath,
  };

  const hostMod = await self.CitrineToolHostModule({
    wasmBinary: cachedHostWasm,
    locateFile: (p) => new URL('wasm/' + p, baseUrl).href,
    preRun: [
      (m) => {
        if (m.ENV) {
          Object.assign(m.ENV, envPairs);
        }
        m.FS.init(
          () => null,
          (ch) => { if (ch !== null && ch !== undefined) outChunks.push(ch & 0xff); },
          (ch) => {
            if (ch !== null && ch !== undefined) {
              const b = ch & 0xff;
              errChunks.push(b);
              if (b === 10) {
                const line = new TextDecoder('utf-8').decode(new Uint8Array(liveErrLine)).trim();
                liveErrLine.length = 0;
                if (line) broadcastToolLog('tool', line, line.slice(0, 64));
              } else if (b !== 13) {
                liveErrLine.push(b);
              }
            }
          }
        );
      },
    ],
  });

  if (typeof hostMod.ccall === 'function') {
    for (const [ek, ev] of Object.entries(envPairs)) {
      try {
        hostMod.ccall('citrine_tool_host_setenv', 'number', ['string', 'string'], [ek, String(ev)]);
      } catch (_) {}
    }
  }

  const FS = hostMod.FS;
  mkdirpSync(FS, projDir);
  mkdirpSync(FS, cacheDir);
  mkdirpSync(FS, '/tmp');

  const enc = new TextEncoder();
  const initialDigests = new Map();
  for (const rel of Object.keys(filesSnapshot)) {
    const cleanRel = rel.replace(/\\/g, '/').replace(/^\/+/, '');
    if (!cleanRel || cleanRel.includes('..')) continue;
    const full = `${projDir}/${cleanRel}`;
    const slash = full.lastIndexOf('/');
    if (slash > 0) mkdirpSync(FS, full.slice(0, slash));
    const val = filesSnapshot[rel];
    const bytes = typeof val === 'string' ? enc.encode(val) : new Uint8Array(val);
    FS.writeFile(full, bytes);
    initialDigests.set(cleanRel, bytes);
  }

  FS.chdir(projDir);
  const dylibPath = '/tmp/citrine_macro_tool.wasm';
  FS.writeFile(dylibPath, sideWasmBytes);

  lastCapturedDsoBase = 0;
  const dsoMemSize = parseDylink0MemorySize(sideWasmBytes);
  await hostMod.loadDynamicLibrary(dylibPath, {
    loadAsync: true,
    global: true,
    nodelete: true,
  });

  const loadedLib = hostMod.LDSO && hostMod.LDSO.loadedLibsByName && hostMod.LDSO.loadedLibsByName[dylibPath];
  const exportsObj = (loadedLib && loadedLib.exports) || hostMod.wasmExports || {};
  const userEntry = exportsObj.__wavellite_user_entry || exportsObj.main;
  if (typeof userEntry !== 'function') {
    throw new Error('Compiled macro tool is missing __wavellite_user_entry');
  }

  const dsoStart = lastCapturedDsoBase >>> 0;
  const dsoEnd = (dsoMemSize > 0 ? dsoStart + dsoMemSize : dsoStart) >>> 0;

  const argvList = [reqObj.tool_script || 'tool.cr'].concat(Array.isArray(reqObj.args) ? reqObj.args.map(String) : []);
  const sp = hostMod.stackSave();
  const ptrs = [];
  for (const a of argvList) {
    const len = hostMod.lengthBytesUTF8(a) + 1;
    const p = hostMod.stackAlloc(len);
    hostMod.stringToUTF8(a, p, len);
    ptrs.push(p);
  }
  const argvPtr = hostMod.stackAlloc((argvList.length + 1) * 4);
  const heap32 = hostMod.HEAPU32 || new Uint32Array(hostMod.wasmMemory.buffer);
  for (let i = 0; i < ptrs.length; i++) heap32[(argvPtr >> 2) + i] = ptrs[i];
  heap32[(argvPtr >> 2) + argvList.length] = 0;

  let exitCode = 0;
  try {
    if (exportsObj.__wavellite_user_entry) {
      exitCode = userEntry(dsoStart, dsoEnd, argvList.length, argvPtr) | 0;
    } else {
      exitCode = userEntry(argvList.length, argvPtr) | 0;
    }
  } catch (err) {
    if (err && (err.name === 'ExitStatus' || typeof err.status === 'number')) {
      exitCode = err.status | 0;
    } else {
      const msg = err && err.message ? err.message : String(err);
      errChunks.push(...enc.encode(`\n[MacroTool Trap] ${msg}\n`));
      exitCode = 1;
    }
  } finally {
    try { hostMod.stackRestore(sp); } catch (_) {}
    try { if (hostMod._wavellite_flush_stdio) hostMod._wavellite_flush_stdio(); } catch (_) {}
    if (liveErrLine.length > 0) {
      const line = new TextDecoder('utf-8').decode(new Uint8Array(liveErrLine)).trim();
      liveErrLine.length = 0;
      if (line) broadcastToolLog('tool', line, line.slice(0, 64));
    }
  }

  const dec = new TextDecoder('utf-8');
  const stdout = dec.decode(new Uint8Array(outChunks));
  const stderr = dec.decode(new Uint8Array(errChunks));

  // Collect all newly created or modified files in `projDir`
  const afterTree = snapshotFsTree(FS, projDir);
  const emittedFiles = [];
  for (const [rel, info] of afterTree.entries()) {
    const curBytes = FS.readFile(info.full);
    const prevBytes = initialDigests.get(rel);
    let changed = !prevBytes || prevBytes.byteLength !== curBytes.byteLength;
    if (!changed && prevBytes) {
      for (let i = 0; i < curBytes.byteLength; i++) {
        if (curBytes[i] !== prevBytes[i]) { changed = true; break; }
      }
    }
    if (changed) {
      emittedFiles.push({ path: rel, bytes: curBytes.slice(0) });
    }
  }

  return { exitCode, stdout, stderr, emittedFiles };
}

function packToolResponseBuffer(result) {
  const enc = new TextEncoder();
  const meta = {
    exitCode: result.exitCode | 0,
    stdout: result.stdout || '',
    stderr: result.stderr || '',
    files: (result.emittedFiles || []).map((f) => ({ path: f.path, size: f.bytes.byteLength })),
  };
  const headerBytes = enc.encode(JSON.stringify(meta));
  let totalPayload = 4 + headerBytes.byteLength;
  for (const f of result.emittedFiles || []) totalPayload += f.bytes.byteLength;

  const packed = new Uint8Array(totalPayload);
  new DataView(packed.buffer).setUint32(0, headerBytes.byteLength, true);
  packed.set(headerBytes, 4);
  let off = 4 + headerBytes.byteLength;
  for (const f of result.emittedFiles || []) {
    packed.set(f.bytes, off);
    off += f.bytes.byteLength;
  }
  return packed;
}

function streamResponseOverSab(latchSab, xferSab, packedBytes, isError = false) {
  const latch = new Int32Array(latchSab);
  const xfer = new Uint8Array(xferSab);
  const cap = xfer.byteLength;

  if (isError) {
    const n = Math.min(packedBytes.byteLength, cap);
    xfer.set(packedBytes.subarray(0, n), 0);
    Atomics.store(latch, 1, n);
    Atomics.store(latch, 0, -1);
    Atomics.notify(latch, 0, 1);
    return;
  }

  let offset = 0;
  while (offset < packedBytes.byteLength) {
    const rem = packedBytes.byteLength - offset;
    const chunkLen = Math.min(rem, cap);
    const isFinal = offset + chunkLen >= packedBytes.byteLength;
    xfer.set(packedBytes.subarray(offset, offset + chunkLen), 0);
    offset += chunkLen;

    Atomics.store(latch, 1, chunkLen);
    Atomics.store(latch, 2, packedBytes.byteLength);
    Atomics.store(latch, 0, isFinal ? 1 : 2);
    Atomics.notify(latch, 0, 1);

    if (!isFinal) {
      // Wait for studio worker to consume chunk and reset latch[0] -> 0
      while (Atomics.load(latch, 0) === 2) {
        Atomics.wait(latch, 0, 2, 50);
      }
    }
  }
}

function packCCompileResponseBuffer(result) {
  const enc = new TextEncoder();
  const objBytes = result.objBytes instanceof Uint8Array ? result.objBytes : new Uint8Array(0);
  const meta = {
    exitCode: result.exitCode | 0,
    errFile: result.errFile || '',
    errLine: result.errLine | 0,
    errCol: result.errCol | 0,
    diagnostics: result.diagnostics || '',
    objSize: objBytes.byteLength,
  };
  const headerBytes = enc.encode(JSON.stringify(meta));
  const packed = new Uint8Array(4 + headerBytes.byteLength + objBytes.byteLength);
  new DataView(packed.buffer).setUint32(0, headerBytes.byteLength, true);
  packed.set(headerBytes, 4);
  if (objBytes.byteLength > 0) {
    packed.set(objBytes, 4 + headerBytes.byteLength);
  }
  return packed;
}

async function compileCTuToMipsObj(baseUrl, reqObj, filesSnapshot) {
  if (!cachedManifest) cachedManifest = await loadWasmManifest(baseUrl);
  const rawSha = String(reqObj.cache_sha || '').trim();
  const cacheKey = rawSha ? `${cachedManifest.toolCompilerSha256 || 'dev'}:${rawSha}` : '';
  const sourcePath = String(reqObj.source_path || '/work/project/main.c').replace(/\\/g, '/');
  const shortLabel = sourcePath.replace(/^\/work\/project\//, '');

  if (cacheKey) {
    const cachedObj = await getCachedMipsObj(cacheKey);
    if (cachedObj && cachedObj.byteLength >= 52 && cachedObj[0] === 0x7f && cachedObj[1] === 0x45) {
      const msg = `Using cached MIPS .o (${shortLabel})`;
      self.postMessage({ type: 'tool-status', text: `${msg}…` });
      broadcastToolLog('info', msg, msg);
      return {
        exitCode: 0,
        objBytes: cachedObj,
        errFile: '',
        errLine: 0,
        errCol: 0,
        diagnostics: '',
      };
    }
  }

  broadcastToolLog('stage', `Clang 24 MIPS R5900: compiling ${shortLabel}…`, `Clang 24: ${shortLabel}`);
  const mod = await getHealthyCompiler(baseUrl);
  if (typeof mod._citrine_cc_compile_mips_obj !== 'function') {
    throw new Error('citrine_tool_compiler.wasm is missing _citrine_cc_compile_mips_obj export (rebuild web artifacts via scripts/build_web.ps1)');
  }

  const FS = mod.FS;
  const projDir = String(reqObj.working_dir || '/work/project').replace(/\\/g, '/');
  mkdirpSync(FS, projDir);
  cleanDirSync(FS, projDir);

  const enc = new TextEncoder();
  const dec = new TextDecoder('utf-8');
  for (const rel of Object.keys(filesSnapshot || {})) {
    const cleanRel = rel.replace(/\\/g, '/').replace(/^\/+/, '');
    if (!cleanRel || cleanRel.includes('..')) continue;
    const full = `${projDir}/${cleanRel}`;
    const slash = full.lastIndexOf('/');
    if (slash > 0) mkdirpSync(FS, full.slice(0, slash));
    const val = filesSnapshot[rel];
    FS.writeFile(full, typeof val === 'string' ? enc.encode(val) : new Uint8Array(val));
  }

  let srcCode = '';
  try {
    srcCode = dec.decode(FS.readFile(sourcePath));
  } catch (_) {
    const relCand = sourcePath.startsWith(`${projDir}/`) ? sourcePath.slice(projDir.length + 1) : shortLabel;
    const snapVal = filesSnapshot && filesSnapshot[relCand];
    if (snapVal !== undefined) {
      srcCode = typeof snapVal === 'string' ? snapVal : dec.decode(snapVal);
    } else {
      return {
        exitCode: 1,
        objBytes: null,
        errFile: sourcePath,
        errLine: 1,
        errCol: 1,
        diagnostics: `C/C++ source file not found in workspace: '${shortLabel}'`,
      };
    }
  }

  const allocCStr = (s) => {
    const bytes = enc.encode(String(s || ''));
    const p = mod._malloc(bytes.byteLength + 1);
    mod.HEAPU8.set(bytes, p >>> 0);
    mod.HEAPU8[(p + bytes.byteLength) >>> 0] = 0;
    return p >>> 0;
  };

  const pSourceFile = allocCStr(sourcePath);
  const pSourceCode = allocCStr(srcCode);
  const pWorkDir = allocCStr(projDir);
  const pCflags = allocCStr(reqObj.cflags || '');
  const pOutObjPtr = mod._malloc(4) >>> 0;
  const pOutObjLen = mod._malloc(4) >>> 0;
  const errFileCap = 1024;
  const pErrFile = mod._malloc(errFileCap) >>> 0;
  const pErrLine = mod._malloc(4) >>> 0;
  const pErrCol = mod._malloc(4) >>> 0;
  const diagCap = 16384;
  const pDiag = mod._malloc(diagCap) >>> 0;

  mod.HEAPU32[pOutObjPtr >> 2] = 0;
  mod.HEAP32[pOutObjLen >> 2] = 0;
  mod.HEAPU8[pErrFile] = 0;
  mod.HEAP32[pErrLine >> 2] = 0;
  mod.HEAP32[pErrCol >> 2] = 0;
  mod.HEAPU8[pDiag] = 0;

  try {
    const rc = mod._citrine_cc_compile_mips_obj(
      pSourceFile,
      pSourceCode,
      pWorkDir,
      pCflags,
      pOutObjPtr,
      pOutObjLen,
      pErrFile,
      errFileCap,
      pErrLine,
      pErrCol,
      pDiag,
      diagCap
    ) | 0;

    const objPtr = mod.HEAPU32[pOutObjPtr >> 2] >>> 0;
    const objLen = mod.HEAP32[pOutObjLen >> 2] | 0;
    const errFile = mod.UTF8ToString(pErrFile);
    const errLine = mod.HEAP32[pErrLine >> 2] | 0;
    const errCol = mod.HEAP32[pErrCol >> 2] | 0;
    const diagnostics = mod.UTF8ToString(pDiag);

    let objBytes = null;
    if (objPtr !== 0 && objLen > 0) {
      objBytes = mod.HEAPU8.subarray(objPtr, objPtr + objLen).slice(0);
      if (typeof mod._citrine_cc_free === 'function') {
        mod._citrine_cc_free(objPtr);
      } else {
        mod._free(objPtr);
      }
    }

    if (rc === 0 && objBytes && objBytes.byteLength >= 52 && cacheKey) {
      await putCachedMipsObj(cacheKey, objBytes);
    }

    return {
      exitCode: rc,
      objBytes,
      errFile,
      errLine,
      errCol,
      diagnostics,
    };
  } finally {
    mod._free(pSourceFile);
    mod._free(pSourceCode);
    mod._free(pWorkDir);
    mod._free(pCflags);
    mod._free(pOutObjPtr);
    mod._free(pOutObjLen);
    mod._free(pErrFile);
    mod._free(pErrLine);
    mod._free(pErrCol);
    mod._free(pDiag);
  }
}

self.onmessage = async (ev) => {
  const data = ev.data || {};
  if (data.cmd !== 'invoke-macro-tool' && data.cmd !== 'compile-c-mips') return;

  const baseUrl = data.baseUrl || new URL('../', self.location.href).href;
  const { latchSab, xferSab, reqJson, filesSnapshot } = data;

  if (data.cmd === 'compile-c-mips') {
    try {
      const reqObj = JSON.parse(reqJson || '{}');
      const ccRes = await compileCTuToMipsObj(baseUrl, reqObj, filesSnapshot || {});
      const packed = packCCompileResponseBuffer(ccRes);
      streamResponseOverSab(latchSab, xferSab, packed, false);
    } catch (err) {
      const msg = err && err.stack ? err.stack : (err && err.message ? err.message : String(err));
      const errBytes = new TextEncoder().encode(msg);
      streamResponseOverSab(latchSab, xferSab, errBytes, true);
    }
    return;
  }

  try {
    const reqObj = JSON.parse(reqJson || '{}');
    const projPrefix = (reqObj.project_dir || '/work/project').replace(/\/+$/, '') + '/';
    let relTool = String(reqObj.tool_script || '').replace(/\\/g, '/');
    if (relTool.startsWith(projPrefix)) {
      relTool = relTool.slice(projPrefix.length);
    } else {
      relTool = relTool.replace(/^\/+/, '');
    }

    const sideWasm = await compileMacroToolSideModule(baseUrl, relTool, filesSnapshot || {});
    const runRes = await runMacroToolInHost(baseUrl, sideWasm, reqObj, filesSnapshot || {});
    const packed = packToolResponseBuffer(runRes);
    streamResponseOverSab(latchSab, xferSab, packed, false);
  } catch (err) {
    const msg = err && err.stack ? err.stack : (err && err.message ? err.message : String(err));
    const errBytes = new TextEncoder().encode(msg);
    streamResponseOverSab(latchSab, xferSab, errBytes, true);
  }
};
