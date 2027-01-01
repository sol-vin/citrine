// =============================================================================
// Citrine Web Studio — Persistent IndexedDB + OPFS Storage, ZIP & CC0 Credits
// =============================================================================
// Dual-Tier Client-Side Persistence:
//   1. IndexedDB (`citrine_studio_v1`):
//      - `projects`: Multi-project tree metadata, `.cr`/YAML/text files, disc
//        configuration (`CD`/`DVD`, `.PAK` mode, `--release`), and lazy asset map.
//      - `blobs`: Automatic binary fallback when OPFS is unavailable.
//      - `tool_cache`: SHA-256 cached `SIDE_MODULE=2` `.wasm` binaries for
//        compile-time `{{ run("tools/*.cr") }}` macro tools.
//   2. Origin Private File System (OPFS — `navigator.storage.getDirectory()`):
//      - Stores binary source/PS2 assets (`citrine_projects/<id>/<key>`)
//      - Stores zero-RAM-copy streaming `.ISO` outputs (`citrine_builds/<id>.iso`)
//   3. Zero-Dependency Browser ZIP Reader/Writer + Auto `CREDITS.txt` Manager
//      for CC0-1.0 Starter Asset Library imports.
// =============================================================================

const DB_NAME = 'citrine_studio_v1';
const DB_VERSION = 1;

const C_CPP_SOURCE_EXTENSIONS = new Set([
  '.c', '.cc', '.cpp', '.cxx', '.h', '.hh', '.hpp', '.hxx', '.inl',
]);

const TEXT_EXTENSIONS = new Set([
  '.cr', '.c', '.cc', '.cpp', '.cxx', '.h', '.hh', '.hpp', '.hxx', '.inl',
  '.yml', '.yaml', '.txt', '.md', '.json', '.fnt', '.bdf', '.hex',
  '.gltf', '.dae', '.obj', '.mtl', '.srt', '.cnf', '.rc', '.xml', '.csv',
]);

const CODE_EDITOR_EXTENSIONS = new Set([
  '.cr', '.c', '.cc', '.cpp', '.cxx', '.h', '.hh', '.hpp', '.hxx', '.inl',
  '.yml', '.yaml', '.txt', '.md', '.cnf', '.rc', '.csv', '.srt',
]);

const ASSET_TEXT_EXTENSIONS = new Set([
  '.json', '.fnt', '.bdf', '.hex', '.gltf', '.dae', '.obj', '.mtl', '.xml',
]);

const ASSET_FOLDER_PREFIXES = [
  'assets/', 'source_assets/', 'album/', 'albums/', 'models_src/', 'fonts_src/', 'videos_src/', '.citrine/',
];

let dbPromise = null;
let openDbInstance = null;

export function isTextPath(relPath) {
  const lower = String(relPath || '').toLowerCase();
  const dot = lower.lastIndexOf('.');
  if (dot < 0) return true;
  return TEXT_EXTENSIONS.has(lower.slice(dot));
}

// Strict classifier: ONLY true Crystal source & human text/config files belong in the Left Editor & `Files` tab!
export function isCodeEditorFile(relPath) {
  const clean = String(relPath || '').replace(/\\/g, '/').replace(/^\/+/, '');
  const lower = clean.toLowerCase();
  if (!clean || lower.startsWith('.citrine/')) return false;
  const dot = lower.lastIndexOf('.');
  const ext = dot >= 0 ? lower.slice(dot) : '';
  if (ext === '.cr' || C_CPP_SOURCE_EXTENSIONS.has(ext)) return true;
  if (ASSET_TEXT_EXTENSIONS.has(ext)) return false;
  if (ASSET_FOLDER_PREFIXES.some((pfx) => lower.startsWith(pfx))) {
    // License / README notes inside asset folders are still readable text, or keep only root/src/docs text files in Files
    return ext === '.cr' || C_CPP_SOURCE_EXTENSIONS.has(ext);
  }
  if (dot < 0) return true;
  return CODE_EDITOR_EXTENSIONS.has(ext);
}

// Returns true if `relPath` is a game media/model/font/texture/audio/video asset (shown in `Assets` tab)
export function isGameAssetPath(relPath) {
  const clean = String(relPath || '').replace(/\\/g, '/').replace(/^\/+/, '');
  if (!clean) return false;
  return !isCodeEditorFile(clean);
}

export function formatBytes(bytes) {
  const n = Number(bytes || 0);
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  if (n < 1024 * 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(2)} MB`;
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

function openStudioDb() {
  if (dbPromise) return dbPromise;
  dbPromise = new Promise((resolve, reject) => {
    if (typeof indexedDB === 'undefined') {
      reject(new Error('IndexedDB is unavailable in this environment'));
      return;
    }
    const req = indexedDB.open(DB_NAME, DB_VERSION);
    req.onupgradeneeded = (ev) => {
      const db = ev.target.result;
      if (!db.objectStoreNames.contains('projects')) {
        db.createObjectStore('projects', { keyPath: 'id' });
      }
      if (!db.objectStoreNames.contains('blobs')) {
        db.createObjectStore('blobs', { keyPath: 'key' });
      }
      if (!db.objectStoreNames.contains('tool_cache')) {
        db.createObjectStore('tool_cache', { keyPath: 'sha' });
      }
    };
    req.onsuccess = () => {
      openDbInstance = req.result;
      resolve(req.result);
    };
    req.onerror = () => reject(req.error || new Error('IndexedDB open failed'));
  });
  return dbPromise;
}

function idbTx(storeName, mode, fn) {
  return openStudioDb().then(
    (db) =>
      new Promise((resolve, reject) => {
        const tx = db.transaction(storeName, mode);
        const store = tx.objectStore(storeName);
        let resVal;
        try {
          const req = fn(store);
          if (req && typeof req.onsuccess !== 'undefined') {
            req.onsuccess = () => {
              resVal = req.result;
            };
            req.onerror = () => reject(req.error);
          } else {
            resVal = req;
          }
        } catch (err) {
          reject(err);
          return;
        }
        tx.oncomplete = () => resolve(resVal);
        tx.onerror = () => reject(tx.error || new Error(`IndexedDB tx error on ${storeName}`));
      })
  );
}

// -----------------------------------------------------------------------------
// OPFS Helpers (with transparent IndexedDB `blobs` fallback)
// -----------------------------------------------------------------------------
async function getOpfsRoot() {
  if (typeof navigator !== 'undefined' && navigator.storage && typeof navigator.storage.getDirectory === 'function') {
    try {
      return await navigator.storage.getDirectory();
    } catch (_) {
      return null;
    }
  }
  return null;
}

function encodeOpfsFileKey(relPath) {
  return encodeURIComponent(String(relPath).replace(/\\/g, '/').replace(/^\/+/, ''));
}

export async function writeBinaryAsset(projectId, relPath, uint8Bytes) {
  const bytes = uint8Bytes instanceof Uint8Array ? uint8Bytes : new Uint8Array(uint8Bytes);
  const cleanRel = String(relPath).replace(/\\/g, '/').replace(/^\/+/, '');
  const opfsKey = encodeOpfsFileKey(cleanRel);
  const root = await getOpfsRoot();

  if (root) {
    try {
      const projRoot = await root.getDirectoryHandle('citrine_projects', { create: true });
      const dir = await projRoot.getDirectoryHandle(projectId, { create: true });
      const fh = await dir.getFileHandle(opfsKey, { create: true });
      if (typeof fh.createWritable === 'function') {
        const writable = await fh.createWritable();
        await writable.write(bytes);
        await writable.close();
        return { storage: 'opfs', size: bytes.byteLength, opfsKey };
      }
    } catch (_) {}
  }

  await idbTx('blobs', 'readwrite', (st) =>
    st.put({ key: `${projectId}::${cleanRel}`, bytes: bytes.slice(0), updatedAt: Date.now() })
  );
  return { storage: 'idb', size: bytes.byteLength, opfsKey };
}

export async function readBinaryAsset(projectId, relPath) {
  const cleanRel = String(relPath).replace(/\\/g, '/').replace(/^\/+/, '');
  const opfsKey = encodeOpfsFileKey(cleanRel);
  const root = await getOpfsRoot();

  if (root) {
    try {
      const projRoot = await root.getDirectoryHandle('citrine_projects', { create: false });
      const dir = await projRoot.getDirectoryHandle(projectId, { create: false });
      const fh = await dir.getFileHandle(opfsKey, { create: false });
      const file = await fh.getFile();
      return new Uint8Array(await file.arrayBuffer());
    } catch (_) {}
  }

  try {
    const rec = await idbTx('blobs', 'readonly', (st) => st.get(`${projectId}::${cleanRel}`));
    if (rec && rec.bytes) {
      return rec.bytes instanceof Uint8Array ? rec.bytes : new Uint8Array(rec.bytes);
    }
  } catch (_) {}
  return null;
}

export async function deleteBinaryAsset(projectId, relPath) {
  const cleanRel = String(relPath).replace(/\\/g, '/').replace(/^\/+/, '');
  const opfsKey = encodeOpfsFileKey(cleanRel);
  const root = await getOpfsRoot();

  if (root) {
    try {
      const projRoot = await root.getDirectoryHandle('citrine_projects', { create: false });
      const dir = await projRoot.getDirectoryHandle(projectId, { create: false });
      await dir.removeEntry(opfsKey);
    } catch (_) {}
  }
  try {
    await idbTx('blobs', 'readwrite', (st) => st.delete(`${projectId}::${cleanRel}`));
  } catch (_) {}
}

export async function getOpfsBuildIsoFile(isoStorageName) {
  const root = await getOpfsRoot();
  if (!root) return null;
  try {
    const buildDir = await root.getDirectoryHandle('citrine_builds', { create: false });
    const fh = await buildDir.getFileHandle(isoStorageName, { create: false });
    return await fh.getFile();
  } catch (_) {
    return null;
  }
}

// -----------------------------------------------------------------------------
// Project CRUD in IndexedDB
// -----------------------------------------------------------------------------
export async function listProjects() {
  try {
    const all = await idbTx('projects', 'readonly', (st) => st.getAll());
    return (all || []).sort((a, b) => (b.updatedAt || 0) - (a.updatedAt || 0));
  } catch (_) {
    return [];
  }
}

export async function loadProjectRecord(id) {
  try {
    return await idbTx('projects', 'readonly', (st) => st.get(id));
  } catch (_) {
    return null;
  }
}

export async function saveProjectRecord(project) {
  const rec = Object.assign({}, project, { updatedAt: Date.now() });
  await idbTx('projects', 'readwrite', (st) => st.put(rec));
  return rec;
}

export async function deleteProjectRecord(projectId) {
  try {
    await idbTx('projects', 'readwrite', (st) => st.delete(projectId));
  } catch (_) {}
  try {
    await idbTx('blobs', 'readwrite', (st) => {
      const req = st.openCursor();
      req.onsuccess = (ev) => {
        const cur = ev.target.result;
        if (!cur) return;
        if (String(cur.key).startsWith(`${projectId}::`)) {
          cur.delete();
        }
        cur.continue();
      };
    });
  } catch (_) {}
  const root = await getOpfsRoot();
  if (root) {
    try {
      const projRoot = await root.getDirectoryHandle('citrine_projects', { create: false });
      await projRoot.removeEntry(projectId, { recursive: true });
    } catch (_) {}
    try {
      const buildDir = await root.getDirectoryHandle('citrine_builds', { create: false });
      await buildDir.removeEntry(`${projectId}.iso`);
    } catch (_) {}
  }
}

// Completely wipes IndexedDB, OPFS, CacheStorage, ServiceWorkers, and Web Storage for Clean Reset
export async function cleanResetAllBrowserStorage() {
  try {
    const db = openDbInstance || (await openStudioDb().catch(() => null));
    if (db) {
      await new Promise((resolve) => {
        try {
          const names = Array.from(db.objectStoreNames || []);
          if (names.length === 0) {
            resolve();
            return;
          }
          const tx = db.transaction(names, 'readwrite');
          for (const n of names) {
            try { tx.objectStore(n).clear(); } catch (_) {}
          }
          tx.oncomplete = () => resolve();
          tx.onerror = () => resolve();
          tx.onabort = () => resolve();
        } catch (_) {
          resolve();
        }
      });
      try { db.close(); } catch (_) {}
    }
    openDbInstance = null;
    dbPromise = null;
    if (typeof indexedDB !== 'undefined') {
      for (const dbName of [DB_NAME, 'citrine_ps2_bios_v1', 'citrine_ps2_memcards_v1']) {
        await new Promise((resolve) => {
          const delReq = indexedDB.deleteDatabase(dbName);
          const timer = setTimeout(resolve, 250);
          delReq.onsuccess = () => { clearTimeout(timer); resolve(); };
          delReq.onerror = () => { clearTimeout(timer); resolve(); };
          delReq.onblocked = () => { clearTimeout(timer); resolve(); };
        });
      }
    }
  } catch (_) {}

  try {
    const root = await getOpfsRoot();
    if (root) {
      try { await root.removeEntry('citrine_projects', { recursive: true }); } catch (_) {}
      try { await root.removeEntry('citrine_builds', { recursive: true }); } catch (_) {}
    }
  } catch (_) {}

  try {
    if (typeof caches !== 'undefined') {
      const keys = await caches.keys();
      await Promise.all(keys.map((k) => caches.delete(k).catch(() => {})));
    }
  } catch (_) {}

  try {
    if (typeof navigator !== 'undefined' && navigator.serviceWorker && navigator.serviceWorker.getRegistrations) {
      const regs = await navigator.serviceWorker.getRegistrations();
      await Promise.all(
        regs.map((r) => {
          const scriptUrl =
            (r.active && r.active.scriptURL) ||
            (r.waiting && r.waiting.scriptURL) ||
            (r.installing && r.installing.scriptURL) ||
            '';
          // Keep stateless `coi-serviceworker.js` registered so static GitHub Pages
          // retains Cross-Origin Isolation (`SharedArrayBuffer`) immediately on reload.
          if (scriptUrl.includes('coi-serviceworker')) {
            return Promise.resolve();
          }
          return r.unregister().catch(() => {});
        })
      );
    }
  } catch (_) {}

  try { localStorage.clear(); } catch (_) {}
  try { sessionStorage.clear(); } catch (_) {}
}

// -----------------------------------------------------------------------------
// Lazy Media Hydration (`/studio/media/*`, `raw.githubusercontent.com` & Git LFS -> OPFS)
// -----------------------------------------------------------------------------
const GIT_LFS_POINTER_PREFIX = 'version https://git-lfs.github.com/spec/v1';

export async function fetchLazyBinaryBytes(meta, authToken = '') {
  if (!meta || !meta.url) return null;
  const isCrossOrigin = /^https?:\/\//i.test(meta.url);
  const fetchOpts = {};
  if (meta.requiresAuth && authToken) {
    fetchOpts.mode = 'cors';
    fetchOpts.headers = {
      Accept: 'application/vnd.github.raw',
      Authorization: `Bearer ${authToken}`,
    };
  } else if (isCrossOrigin) {
    fetchOpts.mode = 'cors';
  } else {
    fetchOpts.credentials = 'same-origin';
  }

  const resp = await fetch(meta.url, fetchOpts);
  if (!resp.ok) {
    throw new Error(`HTTP ${resp.status} fetching media asset ${meta.url}`);
  }
  let bytes = new Uint8Array(await resp.arrayBuffer());

  // Transparently resolve Git LFS pointer files (`media.githubusercontent.com` serves CORS + CORP: cross-origin)
  if (bytes.byteLength > 0 && bytes.byteLength < 320 && meta.lfsUrl) {
    const headTxt = new TextDecoder('utf-8').decode(bytes);
    if (headTxt.startsWith(GIT_LFS_POINTER_PREFIX)) {
      const lfsResp = await fetch(meta.lfsUrl, { mode: 'cors' });
      if (!lfsResp.ok) {
        throw new Error(`HTTP ${lfsResp.status} fetching Git LFS asset ${meta.lfsUrl}`);
      }
      bytes = new Uint8Array(await lfsResp.arrayBuffer());
    }
  }
  return bytes;
}

export async function hydrateLazyBinaryAssets(project, onProgress, options = {}) {
  const binMap = project.binaryFiles || {};
  const paths = Object.keys(binMap);
  const hydrated = {};
  if (paths.length === 0) return hydrated;

  const authToken = String(options.authToken || '').trim();
  const concurrency = Math.min(12, Math.max(1, paths.length));
  const totalBytesExpected = paths.reduce((acc, p) => acc + ((binMap[p] && binMap[p].size) || 0), 0);

  // First check OPFS / IndexedDB cache in parallel batches
  const missing = [];
  let checkCursor = 0;
  let hydratedBytes = 0;
  const cacheWorkers = Array.from({ length: concurrency }, async () => {
    while (checkCursor < paths.length) {
      const relPath = paths[checkCursor++];
      const cached = await readBinaryAsset(project.id, relPath);
      if (cached) {
        hydrated[relPath] = cached;
        hydratedBytes += cached.byteLength;
      } else if (binMap[relPath] && binMap[relPath].url) {
        missing.push(relPath);
      }
    }
  });
  await Promise.all(cacheWorkers);

  if (missing.length === 0) return hydrated;

  // Parallel 12-way download of uncached binary assets over HTTP/2 into OPFS
  let dlCursor = 0;
  let completed = paths.length - missing.length;
  const dlConcurrency = Math.min(12, missing.length);

  const dlWorkers = Array.from({ length: dlConcurrency }, async () => {
    while (dlCursor < missing.length) {
      const relPath = missing[dlCursor++];
      const meta = binMap[relPath];
      const bytes = await fetchLazyBinaryBytes(meta, authToken);
      if (bytes) {
        await writeBinaryAsset(project.id, relPath, bytes);
        hydrated[relPath] = bytes;
        meta.size = bytes.byteLength;
        hydratedBytes += bytes.byteLength;
      }
      completed++;
      if (onProgress) {
        const pct = Math.min(99, Math.round((completed / paths.length) * 100));
        const sizeLabel =
          totalBytesExpected > 0
            ? ` • ${formatBytes(hydratedBytes)} / ${formatBytes(totalBytesExpected)}`
            : '';
        onProgress(`Hydrating assets (${completed}/${paths.length}${sizeLabel}): ${relPath}`, pct);
      }
    }
  });
  await Promise.all(dlWorkers);

  return hydrated;
}

// -----------------------------------------------------------------------------
// CC0-1.0 Starter Asset Library Auto-Attribution (`CREDITS.txt`)
// -----------------------------------------------------------------------------
export function appendCc0Attribution(textFiles, cc0Item, targetRelPath) {
  const header = [
    '==============================================================================',
    'PROJECT ASSET CREDITS & PUBLIC DOMAIN (CC0-1.0) ATTRIBUTIONS',
    'Generated automatically by Citrine Web Studio — honoring original creators.',
    '==============================================================================',
    '',
  ].join('\n');

  let existing = textFiles['CREDITS.txt'] || header;
  const marker = `[${cc0Item.id}]`;
  if (!existing.includes(marker)) {
    const block = [
      `• ${cc0Item.title} (${targetRelPath}) ${marker}`,
      `  Author:  ${cc0Item.author}`,
      `  Source:  ${cc0Item.pack} (${cc0Item.sourceUrl || cc0Item.source_url || ''})`,
      `  License: ${cc0Item.license} (Public Domain Dedication)`,
      '',
    ].join('\n');
    if (!existing.endsWith('\n')) existing += '\n';
    existing += block;
    textFiles['CREDITS.txt'] = existing;
  }
  return textFiles['CREDITS.txt'];
}

// -----------------------------------------------------------------------------
// Compiled Macro-Tool `.wasm` Cache (IndexedDB `tool_cache`)
// -----------------------------------------------------------------------------
export async function getCachedMacroToolWasm(sha) {
  try {
    const rec = await idbTx('tool_cache', 'readonly', (st) => st.get(sha));
    if (rec && rec.wasmBytes) {
      return rec.wasmBytes instanceof Uint8Array ? rec.wasmBytes : new Uint8Array(rec.wasmBytes);
    }
  } catch (_) {}
  return null;
}

export async function putCachedMacroToolWasm(sha, wasmBytes) {
  try {
    const copy = wasmBytes instanceof Uint8Array ? wasmBytes.slice(0) : new Uint8Array(wasmBytes);
    await idbTx('tool_cache', 'readwrite', (st) =>
      st.put({ sha, wasmBytes: copy, createdAt: Date.now() })
    );
  } catch (_) {}
}

// -----------------------------------------------------------------------------
// Compiled PS2 MIPS R5900 C/C++ Object (`.o`) Cache (IndexedDB `tool_cache`)
// -----------------------------------------------------------------------------
export async function getCachedMipsObj(sha) {
  try {
    const rec = await idbTx('tool_cache', 'readonly', (st) => st.get(`c_obj:${sha}`));
    if (rec && rec.objBytes) {
      return rec.objBytes instanceof Uint8Array ? rec.objBytes : new Uint8Array(rec.objBytes);
    }
  } catch (_) {}
  return null;
}

export async function putCachedMipsObj(sha, objBytes) {
  try {
    const copy = objBytes instanceof Uint8Array ? objBytes.slice(0) : new Uint8Array(objBytes);
    await idbTx('tool_cache', 'readwrite', (st) =>
      st.put({ sha: `c_obj:${sha}`, objBytes: copy, createdAt: Date.now() })
    );
  } catch (_) {}
}

// -----------------------------------------------------------------------------
// Pure-JS Browser ZIP Reader & Writer (`DecompressionStream` / `CompressionStream`)
// -----------------------------------------------------------------------------
const CRC32_TABLE = (() => {
  const tbl = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    tbl[i] = c >>> 0;
  }
  return tbl;
})();

function crc32Bytes(bytes) {
  let c = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    c = CRC32_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

export async function extractZipArchive(zipUint8) {
  const bytes = zipUint8 instanceof Uint8Array ? zipUint8 : new Uint8Array(zipUint8);
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let eocd = -1;
  for (let i = bytes.byteLength - 22; i >= Math.max(0, bytes.byteLength - 65558); i--) {
    if (view.getUint32(i, true) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw new Error('Invalid ZIP archive (missing EOCD signature)');

  const count = view.getUint16(eocd + 10, true);
  let cdPos = view.getUint32(eocd + 16, true);
  const dec = new TextDecoder('utf-8');
  const rawEntries = [];

  for (let idx = 0; idx < count; idx++) {
    if (cdPos + 46 > bytes.byteLength || view.getUint32(cdPos, true) !== 0x02014b50) break;
    const method = view.getUint16(cdPos + 10, true);
    const compSize = view.getUint32(cdPos + 20, true);
    const nameLen = view.getUint16(cdPos + 28, true);
    const extraLen = view.getUint16(cdPos + 30, true);
    const commentLen = view.getUint16(cdPos + 32, true);
    const lfhOff = view.getUint32(cdPos + 42, true);
    const name = dec.decode(bytes.subarray(cdPos + 46, cdPos + 46 + nameLen)).replace(/\\/g, '/');
    cdPos += 46 + nameLen + extraLen + commentLen;

    if (!name || name.endsWith('/') || name.includes('..')) continue;
    const lfhNameLen = view.getUint16(lfhOff + 26, true);
    const lfhExtraLen = view.getUint16(lfhOff + 28, true);
    const dataStart = lfhOff + 30 + lfhNameLen + lfhExtraLen;
    const slice = bytes.subarray(dataStart, dataStart + compSize);

    let data;
    if (method === 0) {
      data = slice.slice(0);
    } else if (method === 8) {
      const ds = new DecompressionStream('deflate-raw');
      const w = ds.writable.getWriter();
      w.write(slice).then(() => w.close()).catch(() => {});
      data = new Uint8Array(await new Response(ds.readable).arrayBuffer());
    } else {
      continue;
    }
    rawEntries.push({ name: name.replace(/^\/+/, ''), data });
  }

  // Strip common single top-level folder prefix if all entries share one
  if (rawEntries.length > 0) {
    const firstSlash = rawEntries[0].name.indexOf('/');
    if (firstSlash > 0) {
      const prefix = rawEntries[0].name.slice(0, firstSlash + 1);
      if (rawEntries.every((e) => e.name.startsWith(prefix))) {
        for (const e of rawEntries) {
          e.name = e.name.slice(prefix.length);
        }
      }
    }
  }
  return rawEntries.filter((e) => e.name.length > 0);
}

export async function createProjectZipBlob(filesMap) {
  const enc = new TextEncoder();
  const localParts = [];
  const centralParts = [];
  let localOffset = 0;
  let entryCount = 0;

  const sortedPaths = Object.keys(filesMap).sort();
  for (const relPath of sortedPaths) {
    const cleanName = relPath.replace(/\\/g, '/').replace(/^\/+/, '');
    if (!cleanName) continue;
    const nameBytes = enc.encode(cleanName);
    const rawVal = filesMap[relPath];
    const uncomp = typeof rawVal === 'string' ? enc.encode(rawVal) : (rawVal instanceof Uint8Array ? rawVal : new Uint8Array(rawVal));
    const crc = crc32Bytes(uncomp);

    let comp = uncomp;
    let method = 0;
    if (typeof CompressionStream === 'function' && uncomp.byteLength > 64) {
      const cs = new CompressionStream('deflate-raw');
      const w = cs.writable.getWriter();
      w.write(uncomp).then(() => w.close()).catch(() => {});
      const deflated = new Uint8Array(await new Response(cs.readable).arrayBuffer());
      if (deflated.byteLength < uncomp.byteLength) {
        comp = deflated;
        method = 8;
      }
    }

    const lfh = new Uint8Array(30 + nameBytes.length);
    const ldv = new DataView(lfh.buffer);
    ldv.setUint32(0, 0x04034b50, true);
    ldv.setUint16(4, 20, true);
    ldv.setUint16(6, 0x0800, true); // UTF-8 flag
    ldv.setUint16(8, method, true);
    ldv.setUint32(14, crc, true);
    ldv.setUint32(18, comp.byteLength, true);
    ldv.setUint32(22, uncomp.byteLength, true);
    ldv.setUint16(26, nameBytes.length, true);
    lfh.set(nameBytes, 30);

    const cdh = new Uint8Array(46 + nameBytes.length);
    const cdv = new DataView(cdh.buffer);
    cdv.setUint32(0, 0x02014b50, true);
    cdv.setUint16(4, 20, true);
    cdv.setUint16(6, 20, true);
    cdv.setUint16(8, 0x0800, true);
    cdv.setUint16(10, method, true);
    cdv.setUint32(16, crc, true);
    cdv.setUint32(20, comp.byteLength, true);
    cdv.setUint32(24, uncomp.byteLength, true);
    cdv.setUint16(28, nameBytes.length, true);
    cdv.setUint32(42, localOffset, true);
    cdh.set(nameBytes, 46);

    localParts.push(lfh, comp);
    centralParts.push(cdh);
    localOffset += lfh.byteLength + comp.byteLength;
    entryCount++;
  }

  let cdSize = 0;
  for (const c of centralParts) cdSize += c.byteLength;

  const eocd = new Uint8Array(22);
  const edv = new DataView(eocd.buffer);
  edv.setUint32(0, 0x06054b50, true);
  edv.setUint16(8, entryCount, true);
  edv.setUint16(10, entryCount, true);
  edv.setUint32(12, cdSize, true);
  edv.setUint32(16, localOffset, true);

  return new Blob([...localParts, ...centralParts, eocd], { type: 'application/zip' });
}

export async function triggerDownloadFileOrBlob(fileOrBlob, suggestedName) {
  if (typeof window !== 'undefined' && typeof window.showSaveFilePicker === 'function' && fileOrBlob.size > 64 * 1024 * 1024) {
    try {
      const ext = suggestedName.includes('.') ? suggestedName.slice(suggestedName.lastIndexOf('.')) : '.iso';
      const handle = await window.showSaveFilePicker({
        suggestedName,
        types: [{ description: 'PlayStation 2 File', accept: { 'application/octet-stream': [ext] } }],
      });
      const writable = await handle.createWritable();
      await writable.write(fileOrBlob);
      await writable.close();
      return true;
    } catch (err) {
      if (err && err.name === 'AbortError') return false;
    }
  }

  const url = URL.createObjectURL(fileOrBlob);
  const a = document.createElement('a');
  a.href = url;
  a.download = suggestedName;
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 30_000);
  return true;
}
