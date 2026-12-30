// =============================================================================
// Citrine Web Studio — Streaming `.wasm.gz` Loader & CacheStorage Layer
// =============================================================================
// Downloads `citrine_studio.wasm.gz`, `citrine_tool_compiler.wasm.gz`,
// `citrine_tool_host.wasm`, and `web_link_kit.zip` with progress callbacks,
// decompresses via native `DecompressionStream('gzip')`, validates WebAssembly
// magic headers, and persists in `CacheStorage` keyed by SHA-256 so repeat
// studio loads boot in < 250 ms.
// =============================================================================

export const CITRINE_WASM_CACHE = 'citrine-studio-wasm-v1';

export async function fetchBytesWithProgress(url, expectedBytes, onProgress, cacheMode = 'no-cache') {
  const resp = await fetch(url, { cache: cacheMode, credentials: 'same-origin' });
  if (!resp.ok) {
    throw new Error(`HTTP ${resp.status} fetching ${url}`);
  }
  const total = parseInt(resp.headers.get('content-length') || '0', 10) || expectedBytes || 0;
  if (!resp.body || typeof onProgress !== 'function') {
    const ab = await resp.arrayBuffer();
    if (onProgress) onProgress(ab.byteLength, ab.byteLength);
    return new Uint8Array(ab);
  }

  const reader = resp.body.getReader();
  const chunks = [];
  let loaded = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    loaded += value.byteLength;
    onProgress(loaded, total);
  }

  const out = new Uint8Array(loaded);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.byteLength;
  }
  return out;
}

export async function gunzipIfNeeded(bytes) {
  if (!bytes || bytes.byteLength < 4) {
    throw new Error('Empty WebAssembly payload');
  }
  // Already raw `\0asm`
  if (bytes[0] === 0x00 && bytes[1] === 0x61 && bytes[2] === 0x73 && bytes[3] === 0x6d) {
    return bytes;
  }
  if (bytes.byteLength < 18 || bytes[0] !== 0x1f || bytes[1] !== 0x8b) {
    throw new Error(`Invalid gzip/wasm header (${bytes.byteLength} bytes)`);
  }
  const ds = new DecompressionStream('gzip');
  const writer = ds.writable.getWriter();
  writer.write(bytes).then(() => writer.close()).catch(() => {});
  return new Uint8Array(await new Response(ds.readable).arrayBuffer());
}

export function isValidWasmBinary(bytes) {
  if (!bytes || bytes.byteLength < 1024) return false;
  if (bytes[0] !== 0x00 || bytes[1] !== 0x61 || bytes[2] !== 0x73 || bytes[3] !== 0x6d) return false;
  return true;
}

export async function loadWasmManifest(baseUrl) {
  const fallback = {
    studioSha256: 'dev',
    studioGzBytes: 0,
    toolCompilerSha256: 'dev',
    toolCompilerGzBytes: 0,
    toolHostSha256: 'dev',
    toolHostBytes: 0,
    kitSha256: 'dev',
    hasGzip: true,
  };
  try {
    const resp = await fetch(new URL('wasm/wasm_manifest.json', baseUrl).href, { cache: 'no-store' });
    if (resp.ok) {
      return Object.assign(fallback, await resp.json());
    }
  } catch (_) {}
  return fallback;
}

export async function loadCachedArtifact(baseUrl, cacheSlug, shaTag, fetcher, validator) {
  const useCache = typeof caches !== 'undefined' && shaTag && shaTag !== 'dev';
  const cacheUrl = useCache ? new URL(`__citrine_cache__/${cacheSlug}-${shaTag}`, baseUrl).href : '';
  let cache = null;

  if (useCache) {
    try {
      cache = await caches.open(CITRINE_WASM_CACHE);
      const hit = await cache.match(cacheUrl);
      if (hit) {
        const bytes = new Uint8Array(await hit.arrayBuffer());
        if (!validator || validator(bytes)) {
          return { bytes, fromCache: true };
        }
        await cache.delete(cacheUrl);
      }
    } catch (_) {
      cache = null;
    }
  }

  const fresh = await fetcher();
  if (validator && !validator(fresh)) {
    throw new Error(`Artifact ${cacheSlug} failed integrity check`);
  }

  if (cache && cacheUrl) {
    try {
      const keys = await cache.keys();
      for (const req of keys) {
        if (req.url !== cacheUrl && req.url.includes(`/__citrine_cache__/${cacheSlug}-`)) {
          await cache.delete(req);
        }
      }
      await cache.put(
        cacheUrl,
        new Response(fresh.slice(0), {
          status: 200,
          headers: { 'Content-Type': 'application/octet-stream' },
        })
      );
    } catch (_) {}
  }

  return { bytes: fresh, fromCache: false };
}

export function evaluateEmscriptenModuleFactory(jsText, globalName, sourceUrl) {
  const g = typeof self !== 'undefined' ? self : globalThis;
  if (typeof g[globalName] === 'function') {
    return g[globalName];
  }
  try {
    const fn = new Function(
      `${jsText}\nreturn typeof ${globalName} !== "undefined" ? ${globalName} : globalThis.${globalName};\n//# sourceURL=${sourceUrl}`
    );
    const factory = fn();
    if (typeof factory === 'function') {
      g[globalName] = factory;
      return factory;
    }
  } catch (_) {}

  if (typeof importScripts === 'function') {
    const blobUrl = URL.createObjectURL(new Blob([jsText], { type: 'application/javascript' }));
    try {
      importScripts(blobUrl);
    } finally {
      URL.revokeObjectURL(blobUrl);
    }
    if (typeof g[globalName] === 'function') {
      return g[globalName];
    }
  }
  throw new Error(`Failed to initialize Emscripten module factory: ${globalName}`);
}
